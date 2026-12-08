# ThreadStackAudit.ps1 - the analyzer behind test\win32\thread-stack-audit.ps1
# (T3075).
#
# The rule: production code that runs on Windows does not spawn a thread or a
# std.Thread.Pool with std's default stack. Zig 0.15.2 hands
# `SpawnConfig.stack_size` (16 MB by default) to CreateThread as the stack's
# initial COMMIT, so `std.Thread.spawn(.{}, ...)` charges 16 MB of private bytes
# for as long as the thread lives (T2985, src\os\thread_stack.zig). The fix is
# `std.Thread.spawn(thread_stack.config, ...)` - same 16 MB reserve, 64 KB
# commit - and `thread_stack.poolOptions(...)` for a pool (T3095).
#
# What this reads, line by line (there is no Zig parser on this box, and the
# question is line-shaped):
#
#   default-spawn  `std.Thread.spawn(` whose first argument is `.{}` - on the
#                  same line or the next one (a zig-fmt'd multi-line call puts
#                  each argument on its own line).
#   default-pool   `.init(.{ ... .n_jobs ...` on a std.Thread.Pool with no
#                  `stack_size` - Pool.Options defaults to the same 16 MB.
#
# Not findings:
#   - anything inside a `test` block. Top-level AND nested (`    test "..." {`
#     inside a struct): a block runs from its `test` line to the first later
#     line that is exactly its own indent plus `}`, which is how zig fmt closes
#     it. A test thread lives for one test; the cost this rule exists for is
#     the shipped app's.
#   - a site carrying `// thread-stack-audit: <reason>` on its own line or in
#     the comment lines directly above it. A reason is required; a bare marker waives
#     nothing (that is the state-your-intent convention thread-join-audit and
#     the PS suite's `# persistence:` markers use).
#   - every site in a file carrying `// thread-stack-audit-file: <reason>` in
#     its first 120 lines (a smoke or diagnostic exe that never ships).
#
# Deliberately sets no StrictMode: this file is dot-sourced INTO suite scripts.

$script:TsaSpawnPattern = 'std\.Thread\.spawn\('
$script:TsaDefaultArgPattern = 'std\.Thread\.spawn\(\s*\.\{\s*\}'
$script:TsaPoolInitPattern = '\.init\(\s*\.\{[^}]*\.n_jobs'
$script:TsaMarkerPattern = '//\s*thread-stack-audit:\s*(\S.*)?$'

function Get-ThreadStackTestRanges {
    <#
      Every `test` block in a zig-fmt'd file, top-level or nested, as
      @{ Start = <0-based test line>; End = <0-based closing `}`> }. A block
      that never closes at its own indent gets End = $Lines.Count - 1: a
      truncated or hand-formatted file counts its tail as test code rather than
      inventing findings out of it, and section D of the harness proves the
      sweep still sees production sites.
    #>
    param([string[]]$Lines)

    $ranges = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        # A title may hold any text, `;` and `{` included, so only the shape
        # around it is matched: `test {` or `test "..." {`.
        if ($Lines[$i] -notmatch '^(\s*)test\s*(\{|"(?:[^"\\]|\\.)*"\s*\{)\s*$') { continue }
        $close = $Matches[1] + '}'
        $end = $Lines.Count - 1
        for ($j = $i + 1; $j -lt $Lines.Count; $j++) {
            if ($Lines[$j] -ceq $close) { $end = $j; break }
        }
        [void]$ranges.Add([pscustomobject]@{ Start = $i; End = $end })
    }
    return $ranges
}

function Test-ThreadStackInRanges {
    param($Ranges, [int]$Line)
    foreach ($r in $Ranges) {
        if ($Line -ge $r.Start -and $Line -le $r.End) { return $true }
    }
    return $false
}

function Test-ThreadStackWaived {
    <#
      A `// thread-stack-audit: <reason>` on the site's own line or in the run
      of comment lines directly above it - so one waiver never reaches past a
      line of code to excuse the next site down.
    #>
    param([string[]]$Lines, [int]$Line)
    $k = $Line
    while ($k -ge 0) {
        if ($k -lt $Line -and $Lines[$k] -notmatch '^\s*//') { break }
        if ($Lines[$k] -match $script:TsaMarkerPattern) {
            if ($Matches[1] -and $Matches[1].Trim().Length -gt 0) { return $true }
        }
        $k--
    }
    return $false
}

function Test-ThreadStackFileWaived {
    <#
      `// thread-stack-audit-file: <reason>` within a file's first 120 lines
      waives the whole file: a diagnostic or smoke exe that never ships, or a
      file only a test build imports. Reason required, as for a site marker.
    #>
    param([string[]]$Lines)
    $n = [Math]::Min($Lines.Count, 120)
    for ($k = 0; $k -lt $n; $k++) {
        if ($Lines[$k] -match '//\s*thread-stack-audit-file:\s*(\S.*)?$') {
            if ($Matches[1] -and $Matches[1].Trim().Length -gt 0) { return $true }
        }
    }
    return $false
}

function Get-ThreadStackFindings {
    <#
      Findings in one file, each @{ Path; Line (1-based); Kind; Text }.
    #>
    param([Parameter(Mandatory)][string]$Path)

    $raw = [System.IO.File]::ReadAllText($Path)
    $lines = $raw -split "`r?`n"
    if (Test-ThreadStackFileWaived -Lines $lines) { return @() }
    $ranges = Get-ThreadStackTestRanges -Lines $lines
    $out = New-Object System.Collections.ArrayList

    for ($i = 0; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        $kind = $null
        if ($l -match $script:TsaSpawnPattern) {
            # The call text from the spawn on, plus the next line for a
            # zig-fmt'd multi-line argument list.
            $call = $l.Substring($l.IndexOf('std.Thread.spawn('))
            if ($i + 1 -lt $lines.Count) { $call += ' ' + $lines[$i + 1].Trim() }
            if ($call -match $script:TsaDefaultArgPattern) { $kind = 'default-spawn' }
        }
        elseif ($l -match $script:TsaPoolInitPattern -and $l -notmatch 'stack_size') {
            $kind = 'default-pool'
        }
        if (-not $kind) { continue }
        if (Test-ThreadStackInRanges -Ranges $ranges -Line $i) { continue }
        if (Test-ThreadStackWaived -Lines $lines -Line $i) { continue }
        [void]$out.Add([pscustomobject]@{ Path = $Path; Line = $i + 1; Kind = $kind; Text = $l.Trim() })
    }
    return $out
}

function Get-ThreadStackScope {
    <#
      The .zig files the rule covers: all of src\ except the GTK frontend,
      whose threads are pthreads (mmap'd stacks, committed lazily - the cost
      this rule exists for is Windows-only).
    #>
    param([Parameter(Mandatory)][string]$SrcRoot)
    $gtk = [System.IO.Path]::Combine($SrcRoot, 'apprt', 'gtk') + [System.IO.Path]::DirectorySeparatorChar
    return @(Get-ChildItem -LiteralPath $SrcRoot -Filter *.zig -File -Recurse |
        Where-Object { -not $_.FullName.StartsWith($gtk, [StringComparison]::OrdinalIgnoreCase) })
}

function Get-ThreadStackSweep {
    param([Parameter(Mandatory)][string]$SrcRoot)
    $all = New-Object System.Collections.ArrayList
    foreach ($f in (Get-ThreadStackScope -SrcRoot $SrcRoot)) {
        foreach ($x in @(Get-ThreadStackFindings -Path $f.FullName)) { [void]$all.Add($x) }
    }
    return $all
}
