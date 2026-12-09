# AcceptanceParallel.ps1 - T1960. Run a set of acceptance scripts (normally the
# guard-due set a turn owes) about four at a time instead of one at a time,
# without any worker's clean-slate reaching another worker's app.
#
# WHY THE SUITE WAS SERIAL (scripts\suite-run.ps1 says it at length): every
# script resolves its app as `<repo>\zig-out\bin\ghoztty.exe`, CleanSlate kills
# by that exact ExecutablePath, and every script clears the same
# %LOCALAPPDATA%\ghoztty\*-debug* files. Two scripts out of one repo kill each
# other's apps mid-assertion.
#
# THE SHAPE THAT MAKES IT SAFE WITHOUT EDITING 300 SCRIPTS: a WORKER ROOT per
# slot that looks exactly like the repo. Every top-level directory is a
# junction back to the real one, every top-level file a hard link, and only
# `zig-out` is the worker's own - a fresh tree of hard links to the real
# build's files, so it costs no copy and no disk. A script started from
# `<worker>\test\win32\x.ps1` computes `$repo` from `$PSScriptRoot` like it
# always has, lands on the worker root, and from there EVERY path it derives -
# the exe it launches, the agent beside it, the prefix its clean-slate kills,
# CleanSlate's "is this under the repo" refusal - names that worker's copy and
# nothing else. Path-exact kills were already the rule (CleanSlate.ps1); this
# just gives each worker different paths to be exact about.
#
# The rest of a worker's isolation is environment, set on the child:
#   LOCALAPPDATA            its own, so the -debug state files are its own
#   GHOZTTY_AGENT_INSTANCE  its own agent lineage (pipe, guard, state dir -
#                           the agent's pipe is per-user, not per-directory)
#   GHOZTTY_PIPE_SUFFIX     its own app pipe (scripts that mint their own still
#                           override it, and that is fine)
#   GHOZTTY_IPC_SOCKET      removed: a test never inherits the caller's pane
#
# WHAT CANNOT GO IN A WORKER is decided from each script's own text (comments
# stripped by the PowerShell tokenizer), in three classes:
#
#   parallel   runs in a worker root, up to -Width at once.
#   main       runs from the REAL repo with the caller's environment, exactly as
#              a turn runs it today, one main script at a time - but beside the
#              workers, which share nothing with it. For scripts that hardcode
#              the unscoped agent state dir, the unscoped layout manifest or the
#              repo's literal path: they would be wrong in a worker, and they are
#              harmless next to one.
#   exclusive  runs with NOTHING else running. Box-global state (the clipboard,
#              HKCU, the installer, box-wide leak counts, process-name kills),
#              builds (a rebuild under the workers' hard links), and every
#              script that declares `# @timing-sensitive` - a wall-clock budget
#              measured beside three other GUI scripts measures them.
#
# A script can always opt out by declaring `# @parallel-unsafe`. And because a
# static reading can be wrong, the runner re-runs any non-green row ALONE at the
# end (the suite-run T1137 rule): red beside the others and green alone is
# reported as PARALLEL-SENSITIVE with the line to add, and the alone verdict is
# the one that counts. Interference makes runs red, never green, so that is the
# direction that needs a second opinion.

#
# WHICH REPO A RUN TESTS (T1993). The scripts spell the repo as the literal
# D:\git\ghoztty - 283 of them in a `-Exe`/`-Repo` parameter default. A second
# loop lane runs from its own worktree (D:\git\ghoztty-b), and there that
# default names LANE A's build. So the literal is a fixed spelling
# ($script:ApRepoLiteral), never "whatever repo the runner is in", and EVERY
# phase - worker, main, exclusive, serial, confirm - passes those parameters
# explicitly, re-rooted at the checkout actually running (the worker root, or
# -Repo). A script whose BODY still resolves the literal (Get-ApPinnedPaths)
# cannot be re-rooted by a parameter: in any checkout other than the literal
# one the runner refuses it, as a red `refused` row, rather than let it grade
# the other lane's build and call that this lane's verdict.

Set-StrictMode -Off

. (Join-Path $PSScriptRoot 'RunVerdict.ps1')
. (Join-Path $PSScriptRoot 'TreeIdle.ps1')

# The repo's path as the acceptance scripts spell it. Fixed: in lane B the
# runner's own repo is D:\git\ghoztty-b, and a literal taken from it would not
# recognise a single script's default (the T1983 finding).
$script:ApRepoLiteral = 'D:\git\ghoztty'

# A line carrying this marker holds the literal as DATA (a fixture string fed
# to a pure function, an expected value), not as a path the script resolves.
$script:ApLiteralFixtureMarker = '@repo-literal-fixture'

function Test-ApUnderLiteral {
    # True when $Value is the literal or a path below it - and NOT a sibling
    # that merely shares the prefix (D:\git\ghoztty-b starts with D:\git\ghoztty).
    param([string]$Value, [string]$Literal)
    if (-not $Value -or -not $Value.StartsWith($Literal, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    return ($Value.Length -eq $Literal.Length -or $Value[$Literal.Length] -eq '\')
}

function Test-ApSamePath {
    param([string]$A, [string]$B)
    try {
        $x = [IO.Path]::GetFullPath($A).TrimEnd('\')
        $y = [IO.Path]::GetFullPath($B).TrimEnd('\')
        return [string]::Equals($x, $y, [StringComparison]::OrdinalIgnoreCase)
    } catch { return $false }
}

# --------------------------------------------------------------- classifying

# Declarations a script makes about itself. The two desktop markers are the
# TestDesktop.ps1 exceptions: such a script should not be in an unattended run
# at all, but if it is, it is not going to be in one beside anything.
$script:ApExclusiveMarkers = @('timing-sensitive', 'parallel-unsafe', 'input-desktop-exception', 'user-desktop-launch')

# Code (not comments) that pins a script to EXCLUSIVE. Ordered: the first match
# is the reason printed first. Regexes, case-insensitive.
$script:ApExclusivePatterns = [ordered]@{
    'zig\s+build'                                  = 'builds (CPU, and a rebuild under the workers'' hard-linked zig-out)'
    'taskkill'                                     = 'taskkill (tree/name kills reach past its own worker)'
    'Stop-Process\s+-Name|Get-Process\s+(-Name\s+)?[''"]?ghoztty' = 'finds ghoztty by process NAME'
    'msiexec'                                      = 'drives the installer'
    'Programs\\Ghoztty'                            = 'touches an installed Ghoztty'
    'Clipboard'                                    = 'uses the box-global clipboard'
    'HKCU:'                                        = 'writes the shared HKCU registry'
    'Get-Leaked'                                   = 'counts leaks box-wide (would count the other workers)'
    'zig-out-'                                     = 'uses a build dir outside the worker mirror'
    'suite-run\.ps1|acceptance-parallel\.ps1'      = 'runs other harnesses itself'
}

# Code that pins a script to MAIN (the real repo, one at a time).
$script:ApMainPatterns = [ordered]@{
    'local-agent-debug'                                                   = 'hardcodes the unscoped agent state dir (a worker runs its own lineage)'
    'session-layout-debug'                                                = 'hardcodes the unscoped layout manifest'
    'Remove-Item\s+Env:\\?GHOZTTY_AGENT_INSTANCE|\$env:GHOZTTY_AGENT_INSTANCE\s*=\s*(\$null|''''|"")' = 'drops the agent lineage the worker gave it'
}

# T1994: which of those MAIN reasons mean "cannot run under an agent lineage at
# all". All three do: a lineage moves the agent state dir AND the layout
# manifest (`local-agent-debug-<inst>`, `session-layout-debug-<inst>`), and the
# third drops the lineage outright. In the literal checkout that is harmless -
# main runs under the box's default debug lineage - but in another checkout
# (lane B) the default debug lineage is LANE A's agent, so such a script is
# refused there rather than run against it. Keys of $script:ApMainPatterns.
$script:ApLineageHostileKeys = @($script:ApMainPatterns.Keys)

function Get-ApCodeText {
    <#
    .SYNOPSIS
    The script's text with every comment blanked out and the extents in -Blank
    removed, plus its parse - so patterns are matched against code only.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    $text = $ast.Extent.Text
    $chars = $text.ToCharArray()
    $base = $ast.Extent.StartOffset
    foreach ($t in $tokens) {
        if ($t.Kind -ne [System.Management.Automation.Language.TokenKind]::Comment) { continue }
        for ($i = $t.Extent.StartOffset - $base; $i -lt ($t.Extent.EndOffset - $base); $i++) {
            if ($chars[$i] -ne "`n" -and $chars[$i] -ne "`r") { $chars[$i] = ' ' }
        }
    }
    return [pscustomobject]@{ Ast = $ast; Chars = $chars; Base = $base }
}

function Get-AcceptanceScriptClass {
    <#
    .SYNOPSIS
    Classify one acceptance script: parallel, main or exclusive, with reasons,
    and the parameters a worker must inject.

    .DESCRIPTION
    -RepoLiteral is the real repo's path as scripts spell it (D:\git\ghoztty on
    this box). A PARAMETER whose default starts with it - `[string]$Exe =
    'D:\git\ghoztty\zig-out\bin\ghoztty.exe'` is 280 scripts' idiom - is not a
    reason to refuse the worker: the runner passes that parameter explicitly,
    re-rooted at the worker (Inject). The `if (-not (Test-Path $exe)) { $exe =
    '<repo>\zig-out\...' }` fallback is ignored for the same reason (it fires
    only when the injected path is missing). Any OTHER literal repo path pins the
    script to main.

    -RepoLiteral defaults to the fixed spelling ($script:ApRepoLiteral), never
    to the repo the caller runs from (T1993). Pinned lists the places the BODY
    resolves a path under the literal (Get-ApPinnedPaths): no parameter can
    re-root those, so the runner refuses such a script in any other checkout.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$RepoLiteral = $script:ApRepoLiteral
    )
    $raw = [IO.File]::ReadAllText($Path)
    $parsed = Get-ApCodeText -Path $Path
    $chars = $parsed.Chars
    $inject = [ordered]@{}
    $skip = @()

    $pb = $parsed.Ast.ParamBlock
    if ($pb) {
        foreach ($p in $pb.Parameters) {
            $dv = $p.DefaultValue
            if (-not ($dv -is [System.Management.Automation.Language.StringConstantExpressionAst])) { continue }
            $v = [string]$dv.Value
            if (-not (Test-ApUnderLiteral -Value $v -Literal $RepoLiteral)) { continue }
            $rest = $v.Substring($RepoLiteral.Length).TrimStart('\')
            $inject[$p.Name.VariablePath.UserPath] = $rest
            $skip += $dv.Extent
            for ($i = $dv.Extent.StartOffset - $parsed.Base; $i -lt ($dv.Extent.EndOffset - $parsed.Base); $i++) { $chars[$i] = ' ' }
        }
    }
    $code = -join $chars
    $lit = [regex]::Escape($RepoLiteral)
    $fallback = "(?i)if\s*\(\s*-not\s*\(\s*Test-Path\s+\`$\w+\s*\)\s*\)\s*\{\s*\`$\w+\s*=\s*'$lit\\zig-out\\[^']*'\s*\}"
    $code = [regex]::Replace($code, $fallback, ' ')
    $pinned = @(Get-ApPinnedPaths -Parsed $parsed -Literal $RepoLiteral -Skip $skip -Fallback $fallback)

    $exclusive = @()
    foreach ($m in $script:ApExclusiveMarkers) {
        if ($raw -match "(?m)^[ \t]*#[ \t]*@$([regex]::Escape($m))\b") { $exclusive += "declares # @$m" }
    }
    foreach ($k in $script:ApExclusivePatterns.Keys) {
        if ($code -match "(?i)$k") { $exclusive += $script:ApExclusivePatterns[$k] }
    }
    $main = @()
    $unscoped = @()
    foreach ($k in $script:ApMainPatterns.Keys) {
        if ($code -match "(?i)$k") {
            $main += $script:ApMainPatterns[$k]
            if ($script:ApLineageHostileKeys -contains $k) { $unscoped += $script:ApMainPatterns[$k] }
        }
    }
    # A pattern can match fixture TEXT in a script that never starts an agent
    # (this runner's own harness writes 'local-agent-debug' into fixtures). Such
    # a script declares `# @lineage-safe - <why>` and stays MAIN but is not
    # refused in another checkout. The reason is mandatory: a bare marker is not
    # a claim anybody checked.
    if ($raw -match '(?m)^[ \t]*#[ \t]*@lineage-safe[ \t]+-[ \t]*\S') { $unscoped = @() }
    if ($code -match "(?i)$lit(?![\w.-])") { $main += "spells the repo's literal path ($RepoLiteral) outside an injectable parameter" }

    $class = if ($exclusive.Count -gt 0) { 'exclusive' } elseif ($main.Count -gt 0) { 'main' } else { 'parallel' }
    return [pscustomobject]@{
        Path    = $Path
        Name    = (Split-Path -Leaf $Path)
        Class   = $class
        Reasons = @($exclusive + $main)
        Inject  = $inject
        Pinned  = $pinned
        Unscoped = @($unscoped)
    }
}

function Get-ApPinnedPaths {
    <#
    .SYNOPSIS
    Every string in a script's code that RESOLVES a path under the repo literal
    outside an injectable parameter default - "line N: <value>" each (T1993).

    .DESCRIPTION
    A string counts when it is the literal or begins with `<literal>\` and is
    path-shaped (no second colon, no newline, no < > | "). That is the line
    between `$repo = 'D:\git\ghoztty'` (a path the script will open) and
    "D:\git\ghoztty\src\main.zig:9:1: error" or "PS D:\git\ghoztty> " (text a
    test feeds a parser). Excluded: the injectable parameter defaults (-Skip),
    the Test-Path fallback (it fires only when the injected path is missing, and
    the run's preflight refuses a missing exe), comments (the AST has none), and
    any line marked `# @repo-literal-fixture` - the literal as data handed to a
    pure function.
    #>
    param(
        [Parameter(Mandatory = $true)]$Parsed,
        [Parameter(Mandatory = $true)][string]$Literal,
        [object[]]$Skip = @(),
        [string]$Fallback
    )
    $lines = $Parsed.Ast.Extent.Text -split "`n"
    $lineBase = $Parsed.Ast.Extent.StartLineNumber
    $found = @()
    $nodes = $Parsed.Ast.FindAll({
            param($n)
            $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
            $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst]
        }, $true)
    foreach ($n in $nodes) {
        $v = [string]$n.Value
        if (-not (Test-ApUnderLiteral -Value $v -Literal $Literal)) { continue }
        if ($v -match '[\r\n<>|"]' -or $v.IndexOf(':', 2) -ge 0) { continue }
        $inSkip = $false
        foreach ($s in $Skip) {
            if ($n.Extent.StartOffset -ge $s.StartOffset -and $n.Extent.EndOffset -le $s.EndOffset) { $inSkip = $true; break }
        }
        if ($inSkip) { continue }
        $ln = $n.Extent.StartLineNumber
        $lineText = [string]$lines[$ln - $lineBase]
        if ($lineText -match "#.*$([regex]::Escape($script:ApLiteralFixtureMarker))") { continue }
        if ($Fallback -and $lineText -match $Fallback) { continue }
        $found += "line ${ln}: $v"
    }
    return @($found | Select-Object -Unique)
}

# -------------------------------------------------------------- worker roots

if (-not ('ApNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ApNative {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CreateHardLinkW(string newName, string existing, IntPtr sa);
}
'@
}

function Get-AcceptanceWorkerBase {
    <#
    .SYNOPSIS
    Where the worker roots live: a sibling of the repo, `.<repo>-par`. Outside
    the repo so no search, audit or `git status` walks into a junction loop;
    on the repo's VOLUME because a hard link cannot cross one.
    #>
    param([Parameter(Mandatory = $true)][string]$Repo)
    $parent = Split-Path -Parent $Repo
    return (Join-Path $parent ('.' + (Split-Path -Leaf $Repo) + '-par'))
}

function Test-ApReparsePoint {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return $false }
    return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
}

function Remove-ApJunction {
    <#
    .SYNOPSIS
    Remove a junction and NOTHING it points at. `cmd /c rmdir` without /s
    removes the link itself; PowerShell 5.1's `Remove-Item -Recurse` on a
    junction follows it and empties the TARGET, which here is the real repo.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-ApReparsePoint $Path)) { throw "Remove-ApJunction refuses '$Path': not a junction" }
    cmd /d /c "rmdir `"$Path`"" | Out-Null
    if (Test-Path -LiteralPath $Path) { throw "Remove-ApJunction: '$Path' is still there" }
}

function Remove-ApLinkTree {
    <#
    .SYNOPSIS
    Delete a worker's zig-out: a real directory of hard links. Refuses if any
    DIRECTORY under it is a reparse point (a junction or directory symlink),
    because a recursive delete would follow it out of the worker. A FILE
    symlink is fine - deleting it removes the link, never its target - and the
    real zig-out has two (lib\libghostty-vt*.dylib).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        # T3121: where a file that cannot be deleted is moved instead. Without
        # it, such a file throws a message naming the processes that hold it.
        [string]$TrashDir,
        # Where the holders are looked for: image paths under these directories.
        [string[]]$HolderRoots = @()
    )
    if (-not (Test-Path -LiteralPath $Path)) { return }
    if (Test-ApReparsePoint $Path) { throw "Remove-ApLinkTree refuses '$Path': it is a reparse point" }
    $rp = @(Get-ChildItem -LiteralPath $Path -Recurse -Directory -Force -Attributes ReparsePoint -ErrorAction SilentlyContinue)
    if ($rp.Count -gt 0) { throw "Remove-ApLinkTree refuses '$Path': it contains reparse point $($rp[0].FullName)" }
    try {
        [IO.Directory]::Delete($Path, $true)
        return
    } catch {
        $first = $_.Exception.Message
    }
    # T3121. One file would not go. The shape that does this: a test process
    # leaked from an earlier run (an agent reparented away from its script) is
    # still running the image this tree links to, and the real zig-out has been
    # rebuilt since - so the mirror's link is now the LAST name of a mapped
    # image, which Windows refuses to delete ("Access denied") while it is
    # mapped. Renaming that last name is allowed, so the file is moved aside
    # and the tree is deleted around it; the trash is emptied by a later run
    # once the holder has exited. Nothing is killed: a process running out of
    # the real zig-out may be somebody's dev window, and only its owner knows.
    $stuck = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        try { [IO.File]::Delete($f.FullName) } catch { $stuck += $f }
    }
    $moved = @()
    foreach ($f in $stuck) {
        $holders = @(Get-ApImageHolders -Leaf $f.Name -Roots (@($HolderRoots) + @($Path)))
        $who = if ($holders.Count -gt 0) {
            ($holders | ForEach-Object { "pid $($_.Id) $($_.Path) (started $($_.Started))" }) -join '; '
        } else { 'no process found running an image of that name under the repo or worker zig-out' }
        if (-not $TrashDir) {
            throw "Remove-ApLinkTree: '$($f.FullName)' cannot be deleted - it is held by a running process: $who. Stop that process (by its ExecutablePath) and run again."
        }
        New-Item -ItemType Directory -Force $TrashDir | Out-Null
        $to = Join-Path $TrashDir ("{0}-{1}" -f ([guid]::NewGuid().ToString('N').Substring(0, 8)), $f.Name)
        try {
            [IO.File]::Move($f.FullName, $to)
        } catch {
            throw "Remove-ApLinkTree: '$($f.FullName)' can be neither deleted nor moved aside ($($_.Exception.Message)) - it is held by a running process: $who. Stop that process (by its ExecutablePath) and run again."
        }
        $moved += [pscustomobject]@{ File = $f.FullName; To = $to; Holders = $who }
        Write-Host "  WARNING: $($f.FullName) is held by a running process - $who. Moved aside to $to; a later run deletes it once that process exits. A test process outliving its script is a leak: find which script started it (T3121)." -ForegroundColor Yellow
    }
    try {
        [IO.Directory]::Delete($Path, $true)
    } catch {
        throw "Remove-ApLinkTree: '$Path' still cannot be deleted after moving aside $($moved.Count) held file(s): $($_.Exception.Message) (first error: $first)"
    }
}

function Get-ApImageHolders {
    <#
    .SYNOPSIS
    Running processes whose image is named -Leaf and lives under one of -Roots,
    as { Id; Path; Started }. The holders of a file Remove-ApLinkTree cannot
    delete (T3121). No WMI (T2010), so no command line: the pid, the image
    path and the start time are what identify the leaked process.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Leaf,
        [string[]]$Roots = @()
    )
    $prefixes = @($Roots | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') + '\' })
    foreach ($p in [System.Diagnostics.Process]::GetProcesses()) {
        try {
            $path = [ApProc]::ImagePath($p.Id)
            if (-not $path) { continue }
            if (-not ((Split-Path -Leaf $path) -ieq $Leaf)) { continue }
            $under = $false
            foreach ($pre in $prefixes) { if ($path.StartsWith($pre, [StringComparison]::OrdinalIgnoreCase)) { $under = $true; break } }
            if (-not $under) { continue }
            $started = ''
            try { $started = $p.StartTime.ToString('yyyy-MM-dd HH:mm:ss') } catch {}
            [pscustomobject]@{ Id = $p.Id; Path = $path; Started = $started }
        } finally { $p.Dispose() }
    }
}

function Clear-ApTrash {
    <#
    .SYNOPSIS
    Delete what Remove-ApLinkTree moved aside, best-effort: a file whose holder
    is still running stays for the next run. Returns the number still held.
    #>
    param([Parameter(Mandatory = $true)][string]$TrashDir)
    if (-not (Test-Path -LiteralPath $TrashDir)) { return 0 }
    if (Test-ApReparsePoint $TrashDir) { throw "Clear-ApTrash refuses '$TrashDir': it is a reparse point" }
    $left = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $TrashDir -File -Force -ErrorAction SilentlyContinue)) {
        try { [IO.File]::Delete($f.FullName) } catch { $left++ }
    }
    if ($left -eq 0) { try { [IO.Directory]::Delete($TrashDir, $false) } catch {} }
    return $left
}

function New-ApLinkTree {
    <#
    .SYNOPSIS
    Mirror -Source into -Dest as real directories holding hard links to every
    file. Returns the number of files linked.
    #>
    param([string]$Source, [string]$Dest)
    New-Item -ItemType Directory -Force $Dest | Out-Null
    $n = 0
    $srcLen = $Source.TrimEnd('\').Length
    foreach ($d in (Get-ChildItem -LiteralPath $Source -Recurse -Directory -Force)) {
        if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "New-ApLinkTree: '$($d.FullName)' is a directory link; refusing to mirror through it" }
        New-Item -ItemType Directory -Force (Join-Path $Dest $d.FullName.Substring($srcLen + 1)) | Out-Null
    }
    foreach ($f in (Get-ChildItem -LiteralPath $Source -Recurse -File -Force)) {
        $to = Join-Path $Dest $f.FullName.Substring($srcLen + 1)
        if (-not [ApNative]::CreateHardLinkW($to, $f.FullName, [IntPtr]::Zero)) {
            $err = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
            throw "New-ApLinkTree: CreateHardLink '$to' -> '$($f.FullName)' failed ($err)"
        }
        $n++
    }
    return $n
}

function Sync-AcceptanceWorkerRoot {
    <#
    .SYNOPSIS
    Make -Root a mirror of -Repo: a junction per top-level directory, a hard
    link per top-level file, and its own zig-out of hard links to the real one.

    .DESCRIPTION
    Called at the start of every run, because a top-level file replaced by an
    editor (write-new-then-rename) leaves an old hard link pointing at the old
    contents, and the build it links must be THIS run's build. Every other
    `zig-out*` directory is left out on purpose: a script that wants one is
    exclusive and never runs here.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Repo,
        [Parameter(Mandatory = $true)][string]$Root
    )
    New-Item -ItemType Directory -Force $Root | Out-Null
    $want = @{}
    foreach ($e in (Get-ChildItem -LiteralPath $Repo -Force)) {
        if ($e.Name -like 'zig-out*') { continue }
        $want[$e.Name] = $true
        $dst = Join-Path $Root $e.Name
        if ($e.PSIsContainer) {
            if (Test-Path -LiteralPath $dst) {
                if (-not (Test-ApReparsePoint $dst)) { throw "Sync-AcceptanceWorkerRoot: '$dst' is a real directory, expected a junction" }
                $target = @((Get-Item -LiteralPath $dst -Force).Target)[0]
                if ($target -and ([string]$target).TrimEnd('\') -ieq $e.FullName.TrimEnd('\')) { continue }
                Remove-ApJunction $dst
            }
            cmd /d /c "mklink /J `"$dst`" `"$($e.FullName)`"" | Out-Null
            if (-not (Test-ApReparsePoint $dst)) { throw "Sync-AcceptanceWorkerRoot: junction '$dst' was not created" }
        } else {
            if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Force }
            if (-not [ApNative]::CreateHardLinkW($dst, $e.FullName, [IntPtr]::Zero)) {
                throw "Sync-AcceptanceWorkerRoot: hard link '$dst' failed ($([Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
            }
        }
    }
    # Entries the repo no longer has.
    foreach ($e in (Get-ChildItem -LiteralPath $Root -Force)) {
        if ($e.Name -eq 'zig-out' -or $want.ContainsKey($e.Name)) { continue }
        if (Test-ApReparsePoint $e.FullName) { Remove-ApJunction $e.FullName }
        elseif (-not $e.PSIsContainer) { Remove-Item -LiteralPath $e.FullName -Force }
    }
    $zo = Join-Path $Root 'zig-out'
    $srcZo = Join-Path $Repo 'zig-out'
    # T3121: held files go to a trash beside the worker roots (same volume, so
    # the move is a rename), emptied here on every later sync.
    $trash = Join-Path (Split-Path -Parent $Root) '.trash'
    [void](Clear-ApTrash -TrashDir $trash)
    Remove-ApLinkTree -Path $zo -TrashDir $trash -HolderRoots @($srcZo)
    $linked = 0
    if (Test-Path -LiteralPath $srcZo) { $linked = New-ApLinkTree -Source $srcZo -Dest $zo }
    return $linked
}

function Remove-AcceptanceWorkerRoot {
    <#
    .SYNOPSIS
    Tear a worker root down without touching what it mirrors: every junction
    is unlinked first (never followed), then its own zig-out, then the now
    link-free directory itself.
    #>
    param([Parameter(Mandatory = $true)][string]$Root)
    if (-not (Test-Path -LiteralPath $Root)) { return }
    if (Test-ApReparsePoint $Root) { throw "Remove-AcceptanceWorkerRoot refuses '$Root': it is itself a reparse point" }
    foreach ($e in (Get-ChildItem -LiteralPath $Root -Force)) {
        if (Test-ApReparsePoint $e.FullName) { Remove-ApJunction $e.FullName }
    }
    Remove-ApLinkTree (Join-Path $Root 'zig-out')
    Remove-ApLinkTree $Root
}

function Get-AcceptanceWorkerEnv {
    <#
    .SYNOPSIS
    The environment one worker's children run under (see the file header).
    The lineage stays within the agent's 24-character cap (agent_lineage.zig).
    #>
    param(
        [Parameter(Mandatory = $true)][int]$Index,
        [Parameter(Mandatory = $true)][string]$LocalAppData,
        [int]$RunnerPid = $PID
    )
    return [ordered]@{
        LOCALAPPDATA              = $LocalAppData
        GHOZTTY_AGENT_INSTANCE    = "apw$Index-$RunnerPid"
        GHOZTTY_PIPE_SUFFIX       = "-apw$Index-$RunnerPid"
        GHOZTTY_ACCEPTANCE_WORKER = [string]$Index
    }
}

function Get-AcceptanceMainEnv {
    <#
    .SYNOPSIS
    The environment a NON-worker run (main, exclusive, serial, confirm) gets on
    top of the caller's: nothing in the literal checkout, its own agent lineage
    in any other (T1994).

    .DESCRIPTION
    The app pipe is already private per script (a run-unique
    GHOZTTY_PIPE_SUFFIX), but the local agent's pipe, guard and state dir are
    keyed by build mode plus GHOZTTY_AGENT_INSTANCE - and every debug build on
    the box, lane A's and lane B's alike, derives the SAME default. A lane-B
    persistence run therefore dialed lane A's debug agent, built from another
    tree, and adopted (or was refused by) its sessions. A worker never had the
    problem (Get-AcceptanceWorkerEnv mints a lineage); the phases that run from
    -Repo itself did.

    The literal checkout keeps the box's default lineage byte for byte - lane A
    with one loop behaves exactly as it did - and a script that cannot honor a
    lineage (Unscoped) is refused in the other checkout instead.
    -Foreign is "this run's -Repo is not the literal one".
    #>
    param(
        [Parameter(Mandatory = $true)][bool]$Foreign,
        [int]$RunnerPid = $PID
    )
    if (-not $Foreign) { return [ordered]@{} }
    return [ordered]@{ GHOZTTY_AGENT_INSTANCE = "apm-$RunnerPid" }
}

function Remove-ApLineageRunKeys {
    <#
    .SYNOPSIS
    Delete the HKCU autostart values the given lineages may have written, both
    spellings (`GhozttyAgent-<inst>`, `GhozttyAgent-debug-<inst>`). Returns the
    count removed.

    .DESCRIPTION
    A lineage frees the agent to write its own Run value rather than clobber the
    user's (T1168), and nothing else removes it once the run that minted the
    lineage is over - here the runner minted it, so the runner removes it.
    Deleting a value that was never written is a no-op.
    #>
    param([string[]]$Instances = @())
    $sub = 'Software\Microsoft\Windows\CurrentVersion\Run'
    $removed = 0
    $k = $null
    try { $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($sub, $true) } catch {}
    if ($null -eq $k) { return 0 }
    try {
        foreach ($inst in @($Instances | Where-Object { $_ })) {
            foreach ($n in @("GhozttyAgent-$inst", "GhozttyAgent-debug-$inst")) {
                if ($null -ne $k.GetValue($n)) { $k.DeleteValue($n, $false); $removed++ }
            }
        }
    } finally { $k.Close() }
    return $removed
}

# T2010: process image paths WITHOUT WMI. The runner scores every job on one
# thread, and that thread is also the one that enforces the per-script timeout,
# so anything it calls must be bounded. Get-CimInstance is not: on 2026-10-16 the
# CIMWin32 provider host stalled from about 11:35 to 11:41, every acceptance
# script's own WMI call waited it out, and the runner's never came back - four
# finished scripts unscored and the run idle for half an hour with no children.
# OpenProcess + QueryFullProcessImageName is a kernel call per process and
# cannot wait on another process's health.
if (-not ('ApProc' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class ApProc {
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool QueryFullProcessImageNameW(IntPtr h, int flags, StringBuilder name, ref int size);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr h);
    // PROCESS_QUERY_LIMITED_INFORMATION. Null when the process is gone or
    // cannot be opened (a protected system process).
    public static string ImagePath(int pid) {
        IntPtr h = OpenProcess(0x1000, false, pid);
        if (h == IntPtr.Zero) return null;
        try {
            StringBuilder sb = new StringBuilder(1024);
            int size = sb.Capacity;
            return QueryFullProcessImageNameW(h, 0, sb, ref size) ? sb.ToString(0, size) : null;
        } finally { CloseHandle(h); }
    }
}
'@
}

# T3364: the parent of every process, from one Toolhelp32 snapshot - the same
# no-WMI rule as ApProc, for the descendant walk a failed tree kill falls back on.
# Its own type so a session that already loaded ApProc still gets it.
if (-not ('ApTree' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class ApTree {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct PROCESSENTRY32W {
        public uint dwSize; public uint cntUsage; public uint th32ProcessID; public IntPtr th32DefaultHeapID;
        public uint th32ModuleID; public uint cntThreads; public uint th32ParentProcessID; public int pcPriClassBase;
        public uint dwFlags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile;
    }
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool Process32FirstW(IntPtr snap, ref PROCESSENTRY32W e);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool Process32NextW(IntPtr snap, ref PROCESSENTRY32W e);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr h);
    // pid -> parent pid for every process alive at the snapshot.
    public static Dictionary<int, int> Parents() {
        Dictionary<int, int> map = new Dictionary<int, int>();
        IntPtr snap = CreateToolhelp32Snapshot(0x2, 0);  // TH32CS_SNAPPROCESS
        if (snap == IntPtr.Zero || snap == new IntPtr(-1)) return map;
        try {
            PROCESSENTRY32W e = new PROCESSENTRY32W();
            e.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32W));
            if (!Process32FirstW(snap, ref e)) return map;
            do { map[(int)e.th32ProcessID] = (int)e.th32ParentProcessID; } while (Process32NextW(snap, ref e));
        } finally { CloseHandle(snap); }
        return map;
    }
}
'@
}

function Get-ApDescendants {
    <#
    .SYNOPSIS
    Every live descendant of -RootPid as Process objects, without WMI. A child
    must have started no earlier than its parent, so a reused parent pid never
    adopts an unrelated process (the T1840 rule).
    #>
    param([Parameter(Mandatory = $true)][int]$RootPid)
    $parents = [ApTree]::Parents()
    $kids = @{}
    foreach ($k in $parents.Keys) {
        $pp = $parents[$k]
        if ($pp -eq $k) { continue }
        if (-not $kids.ContainsKey($pp)) { $kids[$pp] = New-Object System.Collections.Generic.List[int] }
        $kids[$pp].Add($k)
    }
    $start = @{}
    $startOf = {
        param([int]$id)
        if (-not $start.ContainsKey($id)) {
            $start[$id] = $null
            try { $start[$id] = ([System.Diagnostics.Process]::GetProcessById($id)).StartTime } catch {}
        }
        return $start[$id]
    }
    $out = @()
    $queue = New-Object System.Collections.Generic.Queue[int]
    $queue.Enqueue($RootPid)
    $seen = @{ $RootPid = $true }
    while ($queue.Count -gt 0) {
        $id = $queue.Dequeue()
        if (-not $kids.ContainsKey($id)) { continue }
        $pStart = & $startOf $id
        foreach ($c in $kids[$id]) {
            if ($seen.ContainsKey($c)) { continue }
            $seen[$c] = $true
            $cStart = & $startOf $c
            if ($null -eq $cStart -or ($null -ne $pStart -and $cStart -lt $pStart)) { continue }
            try { $out += [System.Diagnostics.Process]::GetProcessById($c) } catch { continue }
            $queue.Enqueue($c)
        }
    }
    return $out
}

function Get-ApProcessesUnder {
    <#
    .SYNOPSIS
    Every running process whose image lives under -Prefix (a directory path
    ending in '\'), as { Id; Path }. Never touches WMI (T2010).
    #>
    param([Parameter(Mandatory = $true)][string]$Prefix)
    foreach ($p in [System.Diagnostics.Process]::GetProcesses()) {
        $path = [ApProc]::ImagePath($p.Id)
        if ($path -and $path.StartsWith($Prefix, [StringComparison]::OrdinalIgnoreCase)) {
            [pscustomobject]@{ Id = $p.Id; Path = $path }
        }
        $p.Dispose()
    }
}

function Stop-ApWorkerProcess {
    <#
    .SYNOPSIS
    Kill whatever is still running out of one worker's zig-out (path prefix of
    THAT worker only). Returns the count. The suite-run leak sweep, scoped.
    #>
    param([Parameter(Mandatory = $true)][string]$Root)
    $prefix = (Join-Path $Root 'zig-out').TrimEnd('\') + '\'
    $n = 0
    foreach ($p in @(Get-ApProcessesUnder -Prefix $prefix)) {
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        $n++
    }
    if ($n -gt 0) { Start-Sleep -Milliseconds 400 }
    return $n
}

# The tree killer a timed-out row goes through. A variable only so the harness
# can plant one that fails the way taskkill does (section J of
# test\win32\acceptance-parallel.ps1); nothing else sets it.
$script:ApTreeKillExe = 'taskkill.exe'

function Stop-ApProcessTree {
    <#
    .SYNOPSIS
    Kill a timed-out job's whole process tree and SAY what could not be killed,
    instead of throwing. Returns { Ok; ExitCode; Message }.

    .DESCRIPTION
    T3364. taskkill writes "could not be terminated" (or "not found", when the
    root exits in the gap) to stderr, and PS 5.1 turns a native command's
    stderr into an ErrorRecord that THROWS under the caller's
    ErrorActionPreference = 'Stop' - on 2026-11-21 that took a 32-script due
    sweep down after 26 rows with no verdict line. So taskkill runs under a
    local Continue, its text is kept as the reason, and whatever of the tree is
    still alive afterwards (root and descendants, walked without WMI) is
    stopped directly, so the row can still be scored and the sweep goes on.
    #>
    param([Parameter(Mandatory = $true)][System.Diagnostics.Process]$Process)
    $ErrorActionPreference = 'Continue'
    $text = @(& $script:ApTreeKillExe /T /F /PID $Process.Id 2>&1 | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    $code = $LASTEXITCODE
    $msg = ''
    if ($code -ne 0) {
        $msg = (@($text | Where-Object { $_ -notmatch '^SUCCESS' }) -join ' ').Trim()
        if (-not $msg) { $msg = "taskkill exit $code" }
        # Whatever taskkill left behind, stopped one by one: the job's root is
        # cmd.exe and the script's powershell its child, so the root alone is
        # not enough. Descendants are read before the root goes.
        $left = @(Get-ApDescendants -RootPid $Process.Id)
        $alive = $false
        try { $alive = -not $Process.HasExited } catch {}
        if ($alive) { $left += $Process }
        $survivors = @()
        foreach ($p in $left) {
            try { if (-not $p.HasExited) { $p.Kill() } } catch {}
            try { if (-not $p.WaitForExit(3000)) { $survivors += $p.Id } } catch {}
        }
        if ($survivors.Count -gt 0) { $msg += " (still alive after a direct kill: pid $($survivors -join ', '))" }
    }
    return [pscustomobject]@{ Ok = ($code -eq 0); ExitCode = $code; Message = $msg }
}

# ------------------------------------------------------------------ running

function Start-ApJob {
    <#
    .SYNOPSIS
    Start one script as `powershell -NoProfile -File`, stdout and stderr to
    files, stdin from NUL, with -Env applied on top of this process's
    environment and -Unset removed from it. Returns the job record.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [string[]]$ArgList = @(),
        [Parameter(Mandatory = $true)][string]$LogBase,
        [System.Collections.IDictionary]$Env = @{},
        [string[]]$Unset = @(),
        [string]$WorkingDirectory
    )
    $out = "$LogBase.log"; $err = "$LogBase.err.log"
    $quoted = @($ArgList | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' '
    $psi = New-Object System.Diagnostics.ProcessStartInfo 'cmd.exe'
    $psi.Arguments = "/d /s /c `"powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`" $quoted < NUL > `"$out`" 2> `"$err`"`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }
    foreach ($k in $Unset) { if ($psi.EnvironmentVariables.ContainsKey($k)) { $psi.EnvironmentVariables.Remove($k) } }
    foreach ($k in $Env.Keys) { $psi.EnvironmentVariables[$k] = [string]$Env[$k] }
    $p = [System.Diagnostics.Process]::Start($psi)
    $null = $p.Handle   # cache it, or ExitCode reads empty after exit (PS Start-Process trap)
    return [pscustomobject]@{ Process = $p; Out = $out; Err = $err; Started = Get-Date }
}

function Get-ApRedDetail {
    <#
    .SYNOPSIS
    The lines a RED row prints under itself: where its logs are, and the
    assertions that failed (T2146).

    .DESCRIPTION
    A script's stderr goes to the sibling `.err.log`, and an Assert helper
    that writes FAIL with $host.UI.WriteErrorLine lands there, not in the
    `.log` - so a row that named only the `.log` showed eleven PASS lines and a
    bare '1 FAILURE(S)' with the failing check nowhere in sight (drag-perf,
    T2134). The `.err.log` is named whenever it holds anything, and up to -Max
    FAIL lines from each file are quoted inline, so the cause is on screen
    without opening either. 'FAILURE(S)' verdicts are not FAIL lines.
    #>
    param([string]$Log, [string]$ErrLog, [int]$Max = 3)
    $out = @()
    if ($Log) { $out += "      log: $Log" }
    $errHas = $false
    if ($ErrLog -and (Test-Path -LiteralPath $ErrLog)) {
        try { $errHas = ((Get-Item -LiteralPath $ErrLog).Length -gt 0) -and ([IO.File]::ReadAllText($ErrLog).Trim().Length -gt 0) } catch {}
    }
    if ($errHas) { $out += "      err log: $ErrLog" }
    foreach ($f in @(@($Log, $(if ($errHas) { $ErrLog })) | Where-Object { $_ -and (Test-Path -LiteralPath $_) })) {
        $lines = @()
        try { $lines = @([IO.File]::ReadAllLines($f)) } catch {}
        # Case-SENSITIVE: an evidence path like 'ghoztty-t1825-fail-<stamp>.log'
        # in the verdict line is not a failing assertion.
        $fails = @($lines | Where-Object { $_ -cmatch '\bFAIL\b' } | Select-Object -First $Max)
        foreach ($l in $fails) { $out += "      > $($l.Trim())" }
    }
    return , $out
}

function Split-ApArgs {
    param([string]$Text)
    if (-not $Text) { return @() }
    return @([regex]::Matches($Text, '"[^"]*"|\S+') | ForEach-Object { $_.Value.Trim('"') })
}

function Invoke-AcceptanceRun {
    <#
    .SYNOPSIS
    Run -Jobs (objects with Script = path relative to the repo, Args = string)
    and return one result row per job, in completion order, plus the timeline.

    .DESCRIPTION
    -Width 1 is the SERIAL baseline: every script from the real repo, in the
    given order, with the caller's environment - exactly how a turn runs its due
    list by hand today. -Width N > 1: main and parallel scripts share N slots
    (at most one main at a time, parallel ones each in their slot's worker
    root), then every exclusive script runs with nothing beside it, then every
    non-green row is re-run alone (-NoConfirm skips that).

    -FailFast (T1961) stops STARTING scripts at the first red: whatever is
    already running finishes and is scored, nothing else is launched (no more
    pool jobs, no exclusive ones), and the red is still confirmed alone. The
    jobs that never ran are simply absent from the result rows - the caller
    names them by Seq.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Repo,
        [Parameter(Mandatory = $true)][object[]]$Jobs,
        [int]$Width = 4,
        [Parameter(Mandatory = $true)][string]$LogDir,
        [int]$TimeoutSec = 1800,
        # Upper bound on a script's DECLARED `# suite-timeout-sec:` cap; 0 =
        # honoured in full. suite-run.ps1 -Jobs passes its -MaxTimeoutSec here
        # so a parallel sweep is bounded exactly like a serial one (T1092).
        [int]$MaxTimeoutSec = 0,
        # A job whose whole tree shows no CPU and no output this long is hung and
        # killed then, not at its cap (TreeIdle.ps1; `# suite-idle-sec:` overrides).
        [int]$IdleSec = 300,
        [string]$RepoLiteral,
        [switch]$NoConfirm,
        [switch]$FailFast,
        [scriptblock]$OnResult = { param($r) }
    )
    if (-not $RepoLiteral) { $RepoLiteral = $script:ApRepoLiteral }
    New-Item -ItemType Directory -Force $LogDir | Out-Null
    # T1993: a checkout that is not the literal one (lane B's worktree) cannot
    # run a script whose body resolves the literal - it would grade lane A.
    $foreign = -not (Test-ApSamePath $Repo $RepoLiteral)

    $queue = New-Object System.Collections.ArrayList
    $refusedItems = @()
    $i = 0
    foreach ($j in $Jobs) {
        $abs = Join-Path $Repo $j.Script
        $cls = Get-AcceptanceScriptClass -Path $abs -RepoLiteral $RepoLiteral
        $srcText = [IO.File]::ReadAllText($abs)
        $declared = Get-ScriptTimeout -Text $srcText
        # T1166: a declaration that did not parse is named, not mistaken for none.
        $problem = Get-ScriptTimeoutProblem -Text $srcText
        if ($problem) { Write-Host "  WARNING: $($j.Script) $problem" -ForegroundColor Yellow }
        $cap = $(if ($declared -gt 0) { $declared } else { $TimeoutSec })
        if ($MaxTimeoutSec -gt 0 -and $cap -gt $MaxTimeoutSec) { $cap = $MaxTimeoutSec }
        $item = [pscustomobject]@{
            Seq = $i; Script = $j.Script; Args = [string]$j.Args; Name = $cls.Name
            Class = $(if ($Width -le 1) { 'serial' } else { $cls.Class })
            StaticClass = $cls.Class; Reasons = $cls.Reasons; Inject = $cls.Inject
            Timeout = $cap
            Idle = (Get-ScriptIdleSeconds -Text $srcText -Default $IdleSec)
        }
        if ($foreign -and (@($cls.Pinned).Count -gt 0 -or @($cls.Unscoped).Count -gt 0)) {
            $item | Add-Member -NotePropertyName Pinned -NotePropertyValue @($cls.Pinned)
            $item | Add-Member -NotePropertyName Unscoped -NotePropertyValue @($cls.Unscoped)
            $refusedItems += $item
        } else {
            [void]$queue.Add($item)
        }
        $i++
    }

    $workers = @{}
    if ($Width -gt 1 -and @($queue | Where-Object { $_.Class -eq 'parallel' }).Count -gt 0) {
        $base = Get-AcceptanceWorkerBase -Repo $Repo
        $slotsNeeded = [Math]::Min($Width, @($queue | Where-Object { $_.Class -eq 'parallel' }).Count)
        for ($w = 1; $w -le $slotsNeeded; $w++) {
            $root = Join-Path $base "w$w"
            [void](Stop-ApWorkerProcess -Root $root)
            $linked = Sync-AcceptanceWorkerRoot -Repo $Repo -Root $root
            $local = Join-Path $base "w$w-local"
            if (Test-Path -LiteralPath $local) {
                if (Test-ApReparsePoint $local) { throw "worker LOCALAPPDATA '$local' is a reparse point" }
                [IO.Directory]::Delete($local, $true)
            }
            New-Item -ItemType Directory -Force (Join-Path $local 'ghoztty') | Out-Null
            $workers[$w] = [pscustomobject]@{ Root = $root; Env = (Get-AcceptanceWorkerEnv -Index $w -LocalAppData $local); Linked = $linked }
        }
    }

    # T1994: and the phases that run from -Repo get a lineage of their own when
    # -Repo is another checkout. Every lineage minted here is the runner's to
    # clean up (Remove-ApLineageRunKeys, below).
    $mainEnv = Get-AcceptanceMainEnv -Foreign $foreign
    $minted = @($mainEnv['GHOZTTY_AGENT_INSTANCE']) + @($workers.Values | ForEach-Object { $_.Env['GHOZTTY_AGENT_INSTANCE'] })

    $results = New-Object System.Collections.ArrayList
    $stopped = $false
    foreach ($item in $refusedItems) {
        $now = Get-Date
        $row = [pscustomobject]@{
            Seq = $item.Seq; Name = $item.Name; Script = $item.Script; Args = $item.Args
            Class = $item.Class; Slot = 0; Phase = 'refused'; Kind = 'refused'
            Line = $(if (@($item.Pinned).Count -gt 0) {
                    "REFUSED in $Repo - its body resolves $RepoLiteral (another checkout's build), which no parameter can re-root: $(@($item.Pinned)[0])$(if (@($item.Pinned).Count -gt 1) { " (+$(@($item.Pinned).Count - 1) more)" })"
                } else {
                    # T1994: the default debug lineage here is the OTHER checkout's agent.
                    "REFUSED in $Repo - it cannot run under its own agent lineage ($(@($item.Unscoped) -join '; ')), and the default debug lineage is $RepoLiteral's agent"
                })
            ExitCode = -1; Started = $now; Ended = $now; Log = $null
        }
        & $OnResult $row | Out-Host
        [void]$results.Add($row)
        if ($FailFast) { $stopped = $true }
    }
    # T1993: the injected parameters go to EVERY phase, re-rooted at whichever
    # checkout the child runs in. Before this only a pooled worker got them, so
    # in lane B a main/exclusive/serial/confirm run took its param default and
    # launched lane A's exe. A parameter the job's own arguments already name is
    # left to them.
    $addInject = {
        param($item, [string]$root, [object[]]$argList)
        $out = @($argList)
        foreach ($k in $item.Inject.Keys) {
            if (@($out | Where-Object { $_ -is [string] -and $_ -ieq "-$k" }).Count -gt 0) { continue }
            $out += "-$k"
            $out += $(if ($item.Inject[$k]) { Join-Path $root $item.Inject[$k] } else { $root })
        }
        return $out
    }
    $runOne = {
        param($item, $slot, $phase)
        $suffix = $(if ($phase -eq 'confirm') { '.alone' } else { '' })
        $logBase = Join-Path $LogDir ("{0:D2}-{1}{2}" -f $item.Seq, [IO.Path]::GetFileNameWithoutExtension($item.Name), $suffix)
        $argList = @(Split-ApArgs $item.Args)
        if ($phase -eq 'pool' -and $item.Class -eq 'parallel') {
            $wk = $workers[$slot]
            $argList = @(& $addInject $item $wk.Root $argList)
            $job = Start-ApJob -ScriptPath (Join-Path $wk.Root $item.Script) -ArgList $argList -LogBase $logBase `
                -Env $wk.Env -Unset @('GHOZTTY_IPC_SOCKET') -WorkingDirectory $wk.Root
        } else {
            $argList = @(& $addInject $item $Repo $argList)
            $job = Start-ApJob -ScriptPath (Join-Path $Repo $item.Script) -ArgList $argList -LogBase $logBase `
                -Env $mainEnv -WorkingDirectory $Repo
        }
        $job | Add-Member -NotePropertyName Item -NotePropertyValue $item
        $job | Add-Member -NotePropertyName Slot -NotePropertyValue $slot
        $job | Add-Member -NotePropertyName Phase -NotePropertyValue $phase
        $job | Add-Member -NotePropertyName Watch -NotePropertyValue (
            New-TreeIdleWatch -RootPid $job.Process.Id -LogPaths @($job.Out, $job.Err) -IdleSeconds $item.Idle)
        return $job
    }
    # Done = exited, past its cap, or hung (no CPU and no output in its tree).
    $isOver = {
        param($job)
        if ($job.Process.HasExited) { return $true }
        if (((Get-Date) - $job.Started).TotalSeconds -gt $job.Item.Timeout) { return $true }
        if (Test-TreeIdle -Watch $job.Watch) { $job.Watch.Killed = $true; return $true }
        return $false
    }
    $finish = {
        param($job, [bool]$timedOut)
        $killNote = ''
        if ($timedOut) {
            $kill = Stop-ApProcessTree -Process $job.Process
            if (-not $kill.Ok) { $killNote = " [tree kill incomplete: $($kill.Message)]" }
            try { $job.Process.WaitForExit(10000) | Out-Null } catch {}
        }
        $code = -1
        try { $code = [int]$job.Process.ExitCode } catch {}
        $v = Get-RunVerdict -ExitCode $code -LogPath $job.Out -TimedOut $timedOut -AltLogPath $job.Err
        $vLine = $v.Line
        if ($timedOut -and $job.Watch.Killed) { $vLine = Get-TreeIdleLine -Watch $job.Watch }
        $vLine += $killNote
        if ($job.Item.Class -eq 'parallel' -and $job.Phase -eq 'pool') { [void](Stop-ApWorkerProcess -Root $workers[$job.Slot].Root) }
        $row = [pscustomobject]@{
            Seq = $job.Item.Seq; Name = $job.Item.Name; Script = $job.Item.Script; Args = $job.Item.Args
            Class = $job.Item.Class; Slot = $job.Slot; Phase = $job.Phase
            Kind = $v.Kind; Line = $vLine; ExitCode = $code
            Started = $job.Started; Ended = (Get-Date); Log = $job.Out; ErrLog = $job.Err
        }
        & $OnResult $row | Out-Host
        return $row
    }
    $waitAll = {
        param($running)
        # Poll every running job; return the ones that finished or timed out.
        foreach ($j in @($running)) {
            if (& $isOver $j) {
                [pscustomobject]@{ Job = $j; TimedOut = [bool](-not $j.Process.HasExited) }
            }
        }
    }

    $isRed = { param($row) $row.Kind -notin @('pass', 'skip') }
    if ($Width -le 1) {
        foreach ($item in $queue) {
            if ($stopped) { break }
            $job = & $runOne $item 0 'pool'
            while (-not (& $isOver $job)) { Start-Sleep -Milliseconds 250 }
            $row = & $finish $job (-not $job.Process.HasExited)
            [void]$results.Add($row)
            if ($FailFast -and (& $isRed $row)) { $stopped = $true }
        }
    } else {
        # Pool: parallel + main. Main first in the queue so the one-at-a-time
        # lane starts early; parallel fill the rest.
        $pending = New-Object System.Collections.ArrayList
        foreach ($q in @($queue | Where-Object { $_.Class -eq 'main' })) { [void]$pending.Add($q) }
        foreach ($q in @($queue | Where-Object { $_.Class -eq 'parallel' })) { [void]$pending.Add($q) }
        if ($stopped) { $pending.Clear() }  # -FailFast over a refused row
        $running = New-Object System.Collections.ArrayList
        while ($pending.Count -gt 0 -or $running.Count -gt 0) {
            foreach ($pair in @(& $waitAll $running)) {
                $row = & $finish $pair.Job $pair.TimedOut
                [void]$results.Add($row)
                [void]$running.Remove($pair.Job)
                if ($FailFast -and (& $isRed $row)) { $stopped = $true; $pending.Clear() }
            }
            while ($running.Count -lt $Width -and $pending.Count -gt 0) {
                $mainBusy = @($running | Where-Object { $_.Item.Class -eq 'main' }).Count -gt 0
                $next = $null
                foreach ($p in $pending) {
                    if ($p.Class -eq 'main' -and $mainBusy) { continue }
                    $next = $p; break
                }
                if (-not $next) { break }
                $slot = 0
                if ($next.Class -eq 'parallel') {
                    $busy = @($running | Where-Object { $_.Item.Class -eq 'parallel' } | ForEach-Object { $_.Slot })
                    $slot = @($workers.Keys | Sort-Object | Where-Object { $busy -notcontains $_ })[0]
                    if (-not $slot) { break }
                }
                [void]$pending.Remove($next)
                [void]$running.Add((& $runOne $next $slot 'pool'))
            }
            Start-Sleep -Milliseconds 250
        }
        foreach ($item in @($queue | Where-Object { $_.Class -eq 'exclusive' })) {
            if ($stopped) { break }
            $job = & $runOne $item 0 'pool'
            while (-not (& $isOver $job)) { Start-Sleep -Milliseconds 250 }
            $row = & $finish $job (-not $job.Process.HasExited)
            [void]$results.Add($row)
            if ($FailFast -and (& $isRed $row)) { $stopped = $true }
        }
        if (-not $NoConfirm) {
            foreach ($r in @($results | Where-Object { $_.Phase -eq 'pool' -and $_.Class -ne 'exclusive' -and $_.Kind -notin @('pass', 'skip') })) {
                $item = @($queue | Where-Object { $_.Seq -eq $r.Seq })[0]
                $job = & $runOne $item 0 'confirm'
                while (-not (& $isOver $job)) { Start-Sleep -Milliseconds 250 }
                [void]$results.Add((& $finish $job (-not $job.Process.HasExited)))
            }
        }
    }
    [void](Remove-ApLineageRunKeys -Instances $minted)
    return @($results)
}

function Get-AcceptanceDueJobs {
    <#
    .SYNOPSIS
    The job list for `due`: every blocking DUE row of `guard-due.ps1 check
    -Json`, one job per distinct script + run arguments.

    .DESCRIPTION
    PS 5.1's ConvertFrom-Json hands a JSON array down the pipeline as ONE
    object, so `@(... | ConvertFrom-Json)` is a one-element list holding the
    whole array - and a loop over it sees one row whose `.Kind` is an array of
    every kind. The first cut of this runner did exactly that and answered
    "nothing is due" over 13 due rows. The ForEach-Object unrolls it.

    ORDER (T1961): the most specific harness first - fewest covered files, ties
    in guard order. A row covering three files of one feature is the changed
    feature's own acceptance; a row covering 400 is an audit that any edit
    makes due. With -FailFast that puts the red most likely to be THIS turn's
    in front, before the sweeps that would only repeat it.
    #>
    param([Parameter(Mandatory = $true)][string]$GuardJson)
    $states = @($GuardJson | ConvertFrom-Json | ForEach-Object { $_ })
    $seen = @{}
    $jobs = @()
    foreach ($s in $states) {
        if ($s.Kind -ne 'due' -or $s.Advisory) { continue }
        $key = "$($s.Script)|$($s.RunArgs)"
        # T3326: AckedBy is set by guard-due only while the owning task is
        # OPEN. A job is acked only when EVERY due row that maps to it is: one
        # unacked row sharing the script still owes the run.
        $ackBy = [string]$s.AckedBy
        if ($seen.ContainsKey($key)) {
            $j = $seen[$key]
            if (-not $ackBy) { $j.AckedBy = ''; $j.AckedStatus = ''; $j.AckedTitle = '' }
            elseif ($j.AckedBy -and $j.AckedStatus -notmatch '^in-progress' -and [string]$s.AckedStatus -match '^in-progress') {
                # Two acks on one script: the claimed one wins, so the turn working it runs it.
                $j.AckedBy = $ackBy; $j.AckedStatus = [string]$s.AckedStatus; $j.AckedTitle = [string]$s.AckedTitle
            }
            continue
        }
        $j = [pscustomobject]@{ Script = [string]$s.Script; Args = [string]$s.RunArgs; Files = @($s.Files).Count; Order = $jobs.Count
            AckedBy = $ackBy; AckedStatus = [string]$s.AckedStatus; AckedTitle = [string]$s.AckedTitle }
        $seen[$key] = $j
        $jobs += $j
    }
    return @($jobs | Sort-Object Files, Order | Select-Object Script, Args, AckedBy, AckedStatus, AckedTitle)
}

function Split-AcceptanceAckedJobs {
    <#
    .SYNOPSIS
    T3326: split the `due` job list into the jobs this turn owes and the ones
    acked to an open task that nobody here is working.

    .DESCRIPTION
    A row ACKED to an open task (parity-tasks.ps1 guard-ack) already passes
    `validate`: its red is owned. Re-running it in every turn's sweep only
    re-confirms that red - on 2026-11-21 that was 612s of a 2024s sweep, and on
    2026-11-30 it was every one of the 11 blocking due rows. So it is skipped
    and NAMED, unless:

      - its owning task is in-progress: that is the turn working the red, and
        it needs the verdict (validation criterion 3), or
      - -IncludeAcked asks for everything (a turn that wants the full picture).

    The skip never hides a row that went green: guard-due keeps naming it
    (GUARD ACKED) until a green run stamps it, and the owning task's turn is
    the one that runs it.
    #>
    param([object[]]$Jobs, [switch]$IncludeAcked)
    $run = @(); $skipped = @()
    foreach ($j in @($Jobs)) {
        if ($null -eq $j) { continue }
        $acked = [string]$j.AckedBy
        if ($acked -and -not $IncludeAcked -and [string]$j.AckedStatus -notmatch '^in-progress') { $skipped += $j }
        else { $run += $j }
    }
    return [pscustomobject]@{ Run = @($run); Skipped = @($skipped) }
}

function Get-AcceptanceFinal {
    <#
    .SYNOPSIS
    One verdict per job: the confirm (alone) run when there was one, else the
    pool run. Marks a row PARALLEL-SENSITIVE when it went red beside others
    and green alone.
    #>
    param([object[]]$Results)
    $out = @()
    foreach ($g in @($Results | Group-Object Seq)) {
        $pool = @($g.Group | Where-Object { $_.Phase -in @('pool', 'refused') })[0]
        $alone = @($g.Group | Where-Object { $_.Phase -eq 'confirm' })[0]
        $final = if ($alone) { $alone } else { $pool }
        $sensitive = [bool]($alone -and $pool.Kind -notin @('pass', 'skip') -and $alone.Kind -in @('pass', 'skip'))
        $out += [pscustomobject]@{
            Seq = $pool.Seq; Name = $pool.Name; Script = $pool.Script; Class = $pool.Class
            Kind = $final.Kind; Line = $final.Line; PoolKind = $pool.Kind
            AloneKind = $(if ($alone) { $alone.Kind } else { '' }); ParallelSensitive = $sensitive
        }
    }
    return @($out | Sort-Object Seq)
}

function Test-AcceptanceOverlap {
    <#
    .SYNOPSIS
    The timeline audit: every pair of pool/confirm rows whose run intervals
    overlap and at least one of which had to run alone (exclusive, or a confirm
    re-run), plus more than one main at a time. Empty = the schedule held.
    #>
    param([object[]]$Results)
    $bad = @()
    $rows = @($Results | Where-Object { $_.Phase -ne 'refused' })  # never ran
    for ($a = 0; $a -lt $rows.Count; $a++) {
        for ($b = $a + 1; $b -lt $rows.Count; $b++) {
            $x = $rows[$a]; $y = $rows[$b]
            if (-not ($x.Started -lt $y.Ended -and $y.Started -lt $x.Ended)) { continue }
            $xAlone = ($x.Class -in @('exclusive', 'serial')) -or $x.Phase -eq 'confirm'
            $yAlone = ($y.Class -in @('exclusive', 'serial')) -or $y.Phase -eq 'confirm'
            if ($xAlone -or $yAlone) { $bad += "$($x.Name) [$($x.Class)/$($x.Phase)] overlapped $($y.Name) [$($y.Class)/$($y.Phase)]"; continue }
            if ($x.Class -eq 'main' -and $y.Class -eq 'main') { $bad += "two main scripts at once: $($x.Name) and $($y.Name)" }
            if ($x.Class -eq 'parallel' -and $y.Class -eq 'parallel' -and $x.Slot -eq $y.Slot) { $bad += "one worker slot ran two scripts at once: $($x.Name) and $($y.Name) (w$($x.Slot))" }
        }
    }
    return @($bad)
}
