# ForegroundAudit (T272) - find the acceptance scripts that can still take the
# user's foreground, and keep the interactive-by-design exceptions DECLARED.
#
# T211-T218 moved the GUI suite onto a background desktop (`lib\TestDesktop.ps1`)
# because the user's complaint was that a test run kept stealing their focus.
# T217 closed at 23 of 23 and T218 at 13 of 13, and the fleet-wide claim became
# "the acceptance scripts no longer steal the user's foreground". A later sweep
# found two scripts (`overlay-zorder.ps1`, `split-dim.ps1`) in neither bucket,
# still grabbing - nothing had counted the remainder, so nothing said so. They
# were migrated by T224/T225; this file is what stops the property regrowing.
#
# THE RULE (widened by T276):
#
#     A script under `test\win32\` that can only run on the INPUT DESKTOP must
#     be DECLARED as interactive-by-design in `lib\TestDesktop.ps1`'s header.
#     An undeclared site is a miss.
#
# Being un-runnable in the loop is the property that matters; stealing focus is
# one cause of it, not the definition of it. T272 wrote the rule as "takes the
# foreground" and its sweep therefore could not see `color-contrast.ps1`, which
# calls neither `SendInput` nor `SetForegroundWindow` and was nonetheless
# input-desktop-only: it read the COMPOSITED SCREEN with `GetDC(NULL)` +
# `GetPixel`, and DWM composes only the input desktop. `split-dim.ps1` used the
# same mechanism and made T272's list only because it ALSO grabbed foreground -
# luck, not coverage. So two families of site count, and they share one
# declaration list because they are one exemption:
#
#   * INJECTION / FOREGROUND  - `Get-ForegroundAuditApis`.
#   * SCREEN-DC PROBES        - `Get-ForegroundAuditScreenDcApis`: a read of the
#                               composited screen rather than of a named window
#                               (`CopyFromScreen`, `GetDC`/`GetWindowDC`/
#                               `Graphics.FromHwnd` on a NULL or desktop hwnd).
#
# WHERE A PROBE READS IS NOT WHAT IT READS (the classification rule T225
# measured). `split-dim`'s probe was carried as a terminal-content probe by
# three task files because it sampled a point that lay OVER the terminal; what
# it actually sampled was a layered window in front of it. The question is
# always which window's painter owns those pixels - and a screen DC is exactly
# the mechanism that makes that unanswerable by inspection, because a window
# capture names its target while a screen DC names a point. That is the second
# reason to flag one, beyond the desktop it needs.
#
# What the screen-DC detector cannot see, stated rather than implied: a null
# handle that arrives through a VARIABLE (`$screen = [IntPtr]::Zero;
# GetDC($screen)`) is invisible to a textual rule, as is a P/Invoke declaration
# whose parameter is only ever filled at runtime. The literal call sites are
# what every screen probe in this suite has ever used, and the teeth check
# plants one of those.
#
# It also cannot see the difference between a call and a STRING that spells one,
# and that is not fixable by excluding string tokens: the P/Invoke declarations
# this whole check exists to find live inside `Add-Type` here-strings, which are
# string tokens. A file whose subject is these APIs therefore carries the
# `# foreground-audit:` marker below rather than a narrower pattern.
#
# The declaration and the check are deliberately the same list: an exception
# nobody wrote down is indistinguishable from an oversight, which is exactly how
# those two scripts went quiet. The list lives in the harness header - where a
# reader meets the `-Interactive` escape hatch - and is PARSED from there rather
# than restated here, so the prose a human reads and the set the check enforces
# cannot drift apart.
#
# Declaration grammar, one entry per line, anywhere in `lib\TestDesktop.ps1`:
#
#     # @input-desktop-exception: <script>.ps1 -- <one-line reason>
#
# Three finding kinds, all of them the defect, all enforced at zero:
#
#   * `undeclared`            - a live grab site in a script that is not on the
#                               list. File the migration, or declare it.
#   * `stale-declaration`     - a declared script that no longer grabs (or no
#                               longer exists). A list naming scripts that do not
#                               need naming is how a real miss gets waved through.
#   * `malformed-declaration` - a marker line the parser could not read, or a
#                               header with no declarations at all. A list that
#                               silently evaporates would turn every violation
#                               into a pass.
#
# The declaration list is how an INTERACTIVE script is exempted, and it is the
# only way: a grab that is not on it is a finding, full stop. There is a second,
# narrower marker for a different thing - a file that NAMES these APIs without
# calling them:
#
#     # foreground-audit: <reason>
#
# the same state-your-intent convention the `# persistence:`, `# exitcode-audit:`,
# `# skip-audit:`, `# verdict-audit:` and `# asserted-nothing-audit:` markers
# use. Today it is carried by exactly one file, this rule's own acceptance
# script, whose fixtures are string literals holding the very P/Invokes it
# detects. It is NOT an alternative to declaring an interactive script: a marked
# file must still not take the foreground, and the reason has to say why it
# cannot.
#
# WHAT COUNTS AS A SITE. Live code only: a token that is not a PowerShell
# comment, and not a `//` or `/* */` comment inside an embedded C# here-string.
# Two thirds of the suite MENTIONS `SendInput` - in a header explaining that it
# is dead on a background desktop - and reading those as violations would push
# 22 innocent scripts onto the exception list, which is the same rot from the
# other direction. That is not hypothetical for the screen-DC family either:
# eleven scripts name `CopyFromScreen` in a header saying it is dead there, and
# exactly one calls it. Three shapes count:
#
#   1. One of the watched user32 entry points (`Get-ForegroundAuditApis`) in
#      live code, including inside an `Add-Type` here-string, which is where the
#      P/Invoke declarations actually live.
#   1b. A screen-DC read (`Get-ForegroundAuditScreenDcPattern`) in live code.
#      The NULL is load-bearing: `GetDC($hwnd)` is a window DC and is not a
#      finding, so a P/Invoke DECLARATION (`extern IntPtr GetDC(IntPtr hWnd)`)
#      never trips this - only a call site that names the screen does.
#   2. `New-TestDesktop -Interactive` hardcoded. The hatch skips the desktop
#      entirely and drives the app the old way; the header says it is "for
#      debugging by hand only ... never how an acceptance run is scored", and a
#      script that pins it on is a foreground grab with no P/Invoke in it.
#      `-Interactive:$Interactive` is the normal forwarding of a debug switch
#      and is not a finding.
#
# SCOPE: `test\win32\*.ps1` AND `test\win32\lib\*.ps1` (T780). It used to be the
# top level alone, on the grounds that `lib\` holds the harness itself and
# `TestDesktop.ps1` owns the interactive hatch and therefore a legitimate
# `SendInput`. That reasoning covers ONE file and was written as a directory
# exclusion, which is the same miss shape T272 and T276 each closed, one level
# up: a new `lib\` helper that read the composited screen would make EVERY
# script calling it input-desktop-only, and not one of them would be flagged,
# because the site would not be in a swept file. Measured 2026-08-11 and again
# when this widened: zero such helpers exist, so this closes the hole before it
# is used rather than after.
#
# A helper is not an acceptance script, so it is not exempted the same way. The
# declaration list answers "this SCRIPT can only run on the input desktop"; a
# helper that holds these APIs by design - the desktop harness's own hatch, the
# capability probe whose whole job is to ask whether `SendInput` is accepted
# here - is a different claim, and it carries its own one-line marker instead:
#
#     # input-desktop-helper: <reason>
#
# honoured only for a file under `lib\`, and only with a reason after it. The
# point is that the exemption is a line a reader can find, with a why on it,
# rather than a directory that was silently out of scope. A top-level
# acceptance script that carries the marker is still a finding - a helper
# marker is not a second way to declare a script - and a `lib\` file that
# carries one while grabbing nothing is a stale marker, for the same reason a
# stale declaration is: a list naming files that do not need naming is how a
# real miss gets waved through.
#
# A HELPER'S CALLERS (T2730). The helper marker exempts the helper; it says
# nothing about the scripts that call it, and a script that drives the real
# pointer only through `Invoke-FrameLabInput` is exactly as input-desktop-only
# as one that calls `SendInput` itself - while its own text holds no site at
# all. So `divider-ghost.ps1 -Live` read as needing nothing, its declaration
# read as STALE, and section F never asked it for a presence gate: the T780
# hole from the other side. A `lib\` file therefore names the functions that
# take the input desktop, one per line:
#
#     # input-desktop-entry: <Function> [unless -Param[, -Param]] -- <reason>
#
# and a CALL to one, from any other swept file, is a site (family `helper`).
# The `unless` list names the parameters that turn a call off the real screen
# (a caller-supplied `-Sink`, a `-DryRun`); passing one - with anything but a
# literal `$null`/`$false` - makes the call not a site. A call that reaches the
# entry but is refused by design (a test proving the presence gate refuses a
# live run) carries `# input-desktop-call: <reason>` on the line above it or at
# the end of its own line: the same state-your-intent shape, findable, with a
# why on it.
#
# Named rather than derived, on purpose. Derivation ("a function whose body
# reaches a site") cannot see a site that lives in an embedded C# type the
# function only instantiates, cannot see a mechanism outside the watched API
# list (Windows.Graphics.Capture, which photographs only the input desktop),
# and would wrongly mark a capability PROBE - `Get-TestDesktopCapability` asks
# whether `SendInput` works and is safe anywhere. An entry is honoured only
# under `lib\` (elsewhere it is a `malformed-declaration`), and an entry naming
# a function its file does not define is a `stale-declaration`, so the list
# cannot quietly outlive a rename.
#
# A `lib\` helper that genuinely IS input-desktop-only can still be DECLARED,
# by its path: `@input-desktop-exception: lib\<name>.ps1 -- <reason>`. Files are
# keyed by their path relative to `test\win32`, so the two directories cannot
# be confused with each other.
#
# `scripts\` is out of scope on purpose, and the scope was measured rather than
# assumed: run over `scripts\*.ps1` + `scripts\lib\*.ps1` on 2026-08-11 this
# finds ZERO sites - re-measured the same day with the widened screen-DC family
# (29 files, still zero). Those are tools the user RUNS - a launcher that raises
# the window it just started is doing its job - so the rule "declare it or it is
# a miss" does not transfer, and widening the sweep would mean writing a second
# policy for a set that is currently empty.
#
# Acceptance: `test\win32\foreground-audit.ps1` (analyzer both directions, the
# live sweep, and a `-TeethCheck` that plants a real violator in the swept
# directory and requires the sweep to find it).

# foreground-audit: this file IS the watch list - every API it names lives in a
# string literal in `Get-ForegroundAuditApis` / `Get-ForegroundAuditScreenDcApis`
# and none of them is ever called. It launches nothing and takes no foreground.
# (It matched the marker already, off the grammar line above; stating it here
# makes the exemption deliberate rather than a side effect of documenting it.)

# Deliberately sets no StrictMode: this file is dot-sourced INTO suite scripts,
# and a mode set here would silently change how every one of them evaluates.

# The user32 entry points that take the input desktop. Injection and foreground
# theft both, because a script that only moves the cursor has still reached out
# of its sandbox and onto the user's screen.
function Get-ForegroundAuditApis {
    return @(
        'SendInput'
        'SetForegroundWindow'
        'keybd_event'
        'mouse_event'
        'SetCursorPos'
        'SwitchToThisWindow'
    )
}

function Get-ForegroundAuditPattern {
    return '\b(' + ((Get-ForegroundAuditApis) -join '|') + ')\b'
}

# The screen-DC family (T276): a read of the COMPOSITED SCREEN rather than of a
# named window. Dead off the input desktop - DWM composes only that one - and
# unable to say which window's painter owns the pixels it returns. Reported for
# documentation; the pattern below is what actually matches.
function Get-ForegroundAuditScreenDcApis {
    return @(
        'CopyFromScreen'
        'GetDC(NULL)'
        'GetWindowDC(NULL)'
        'Graphics.FromHwnd(NULL)'
    )
}

function Get-ForegroundAuditScreenDcPattern {
    # A null-ish hwnd, in every spelling this suite writes: PowerShell
    # (`[IntPtr]::Zero`), C# inside an Add-Type here-string (`IntPtr.Zero`,
    # `(IntPtr)0`), a bare `0`, and the desktop window itself.
    # `[\w.\[\]:]*` lets the desktop-window call carry its own qualifier -
    # `[Drv]::GetDesktopWindow()` in PowerShell, `Native.GetDesktopWindow()` in
    # an embedded C# body - without which the one spelling a script would
    # actually write is the one that slips through.
    $nul = '(?:\[IntPtr\]::Zero|IntPtr\.Zero|\(\s*IntPtr\s*\)\s*0|0|null|NULL|' +
           '[\w.\[\]:]*GetDesktopWindow\s*\(\s*\))'
    return '\bCopyFromScreen\b|\b(?:GetDC|GetWindowDC|FromHwnd)\s*\(\s*' + $nul + '\s*\)'
}

# Strip the comments an embedded C# body can carry, so a `// SendInput is dead
# here` note inside an Add-Type here-string is not read as a call.
function Remove-ForegroundAuditEmbeddedComments([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $t = [regex]::Replace($Text, '/\*.*?\*/', '', 'Singleline')
    # Not http:// - a URL is not a comment, and eating one would hide a match
    # that follows it on the same line.
    $t = [regex]::Replace($t, '(?<!:)//[^\r\n]*', '')
    return $t
}

# The same erasure, LENGTH-PRESERVING: every removed character becomes a space
# and every newline survives, so offsets into the scrubbed text still name the
# line they came from. The screen-DC pass needs this and the foreground pass
# does not, because a screen-DC call site spans SEVERAL PowerShell tokens
# (`[Drv]`, `::`, `GetDC`, `(`, `[IntPtr]`, `::`, `Zero`, `)`) while every
# watched user32 name is one identifier token on its own.
function Hide-ForegroundAuditSpan([string]$Text, [int]$Start, [int]$Length) {
    $sb = New-Object System.Text.StringBuilder $Text
    for ($i = $Start; $i -lt ($Start + $Length) -and $i -lt $Text.Length; $i++) {
        $c = $Text[$i]
        if ($c -ne "`n" -and $c -ne "`r") { [void]$sb.Replace($c, ' ', $i, 1) }
    }
    return $sb.ToString()
}

function Get-ForegroundAuditLiveText([string]$Source, $Tokens) {
    $t = $Source
    foreach ($tok in $Tokens) {
        if ($tok.Kind -ne 'Comment') { continue }
        $t = Hide-ForegroundAuditSpan $t $tok.Extent.StartOffset `
            ($tok.Extent.EndOffset - $tok.Extent.StartOffset)
    }
    # C# comments inside an Add-Type here-string, blanked in place for the same
    # reason. `(?<!:)` keeps a URL from eating the rest of its line.
    foreach ($rx in @('/\*[\s\S]*?\*/', '(?<!:)//[^\r\n]*')) {
        foreach ($m in @([regex]::Matches($t, $rx))) {
            $t = Hide-ForegroundAuditSpan $t $m.Index $m.Length
        }
    }
    return $t
}

# ---------------------------------------------------------------------------
# The declaration list, parsed out of the harness header.
# ---------------------------------------------------------------------------
function Get-ForegroundAuditDeclarations {
    <#
      Returns one object per marker line: Script, Reason, Line, Malformed.
      `-Text` may be passed instead of `-Path` so the acceptance script can drive
      the parser from fixtures without writing a harness to disk.
    #>
    param(
        [string]$Path,
        [string[]]$Text
    )
    # `@()` is load-bearing: a one-element [string[]] unrolls to a bare string
    # through an `if`, and indexing THAT walks characters - so a header holding a
    # single declaration parsed as zero declarations (found by T780's fixtures).
    $lines = @(if ($null -ne $Text) { $Text } else { Get-Content -LiteralPath $Path })
    $out = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if ($l -notmatch '@input-desktop-exception:') { continue }
        $rest = ($l -split '@input-desktop-exception:', 2)[1]
        # An optional `lib\` prefix (T780): a helper that genuinely needs the
        # input desktop is declared by path, so it cannot be confused with a
        # top-level script of the same name.
        if ($rest -match '^\s*(?<s>(?:lib[\\/])?[A-Za-z0-9._\-]+\.ps1)\s+--\s+(?<r>\S.*)$') {
            [void]$out.Add([pscustomobject]@{
                Script    = ($Matches['s'].Trim() -replace '/', '\')
                Reason    = $Matches['r'].Trim()
                Line      = $i + 1
                Malformed = $false
            })
        } else {
            [void]$out.Add([pscustomobject]@{
                Script    = ''
                Reason    = $rest.Trim()
                Line      = $i + 1
                Malformed = $true
            })
        }
    }
    return $out
}

# A file that NAMES the watched APIs without calling them - see the header. The
# marker is read off the raw lines rather than the AST, so a file can carry it
# in its comment-based help as well as in a plain comment.
function Test-ForegroundAuditExempt {
    param(
        [string]$Path,
        [string[]]$Text
    )
    $lines = @(if ($null -ne $Text) { $Text } else { Get-Content -LiteralPath $Path })
    foreach ($l in $lines) { if ($l -match '#\s*foreground-audit:') { return $true } }
    return $false
}

# A harness helper under `lib\` that holds these APIs BY DESIGN - see the header.
# The reason is required: a bare marker states no intent, so it is not honoured
# and the file reads as an undeclared site, which is loud rather than silent.
function Test-ForegroundAuditHelperMarker {
    param(
        [string]$Path,
        [string[]]$Text
    )
    $lines = @(if ($null -ne $Text) { $Text } else { Get-Content -LiteralPath $Path })
    foreach ($l in $lines) { if ($l -match '#\s*input-desktop-helper:\s*\S') { return $true } }
    return $false
}

# The key a declaration names and a swept file answers to: the path relative to
# the acceptance root (`split-dim.ps1`, `lib\TestDesktop.ps1`). Falls back to the
# leaf when there is no root to measure against, which is how the self-test
# drives the analyzer over a scratch directory.
function Get-ForegroundAuditKey {
    param(
        [string]$Path,
        [string]$Root
    )
    $leaf = Split-Path $Path -Leaf
    if ([string]::IsNullOrWhiteSpace($Root)) { return $leaf }
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        $base = [System.IO.Path]::GetFullPath($Root)
    } catch { return $leaf }
    if (-not $base.EndsWith('\')) { $base += '\' }
    if ($full.StartsWith($base, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $full.Substring($base.Length)
    }
    return $leaf
}

# ---------------------------------------------------------------------------
# Input-desktop entry points named by lib\ helpers (T2730) - see the header.
# ---------------------------------------------------------------------------
function Get-ForegroundAuditEntryDecls {
    <#
      One object per `# input-desktop-entry:` line in ONE file: Function,
      Unless (parameter names, no dash), Reason, Line, Key, Path, Malformed,
      Defined (the file defines that function). `-Text` drives it from fixtures.
    #>
    param(
        [string]$Path,
        [string[]]$Text,
        [string]$Key
    )
    $lines = @(if ($null -ne $Text) { $Text } else { Get-Content -LiteralPath $Path })
    $out = New-Object System.Collections.ArrayList
    $defined = $null
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -notmatch '^\s*#\s*input-desktop-entry:(?<rest>.*)$') { continue }
        $rest = $Matches['rest'].Trim()
        if ($null -eq $defined) {
            $defined = @{}
            $tk = $null; $er = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseInput(
                ($lines -join "`n"), [ref]$tk, [ref]$er)
            foreach ($fd in @($ast.FindAll({ param($n)
                $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))) {
                $defined[$fd.Name] = $true
            }
        }
        if ($rest -match '^(?<f>[A-Za-z][\w-]*)(?:\s+unless\s+(?<u>-[A-Za-z]\w*(?:\s*,\s*-[A-Za-z]\w*)*))?\s+--\s+(?<r>\S.*)$') {
            $unless = @()
            if ($Matches['u']) {
                $unless = @($Matches['u'] -split ',' | ForEach-Object { $_.Trim().TrimStart('-') } | Where-Object { $_ })
            }
            [void]$out.Add([pscustomobject]@{
                Function  = $Matches['f']
                Unless    = $unless
                Reason    = $Matches['r'].Trim()
                Line      = $i + 1
                Key       = $Key
                Path      = $Path
                Malformed = $false
                Defined   = $defined.ContainsKey($Matches['f'])
            })
        } else {
            [void]$out.Add([pscustomobject]@{
                Function = ''; Unless = @(); Reason = $rest; Line = $i + 1
                Key = $Key; Path = $Path; Malformed = $true; Defined = $false
            })
        }
    }
    return $out
}

# A hashtable Function -> entry, from the good, honoured (lib\) entries.
function ConvertTo-ForegroundAuditEntryTable([object[]]$Entries) {
    $t = @{}
    foreach ($e in @($Entries)) {
        if ($null -eq $e -or $e.Malformed -or -not $e.Function) { continue }
        if ("$($e.Key)" -notmatch '^lib[\\/]' -and $e.Key) { continue }
        $t[$e.Function] = $e
    }
    return $t
}

# Is this argument "off" - a literal $null / $false / 0, which does not move the
# call off the real screen?
function Test-ForegroundAuditNullArg($Arg) {
    if ($Arg -is [System.Management.Automation.Language.VariableExpressionAst]) {
        return ($Arg.VariablePath.UserPath -in @('null', 'false'))
    }
    if ($Arg -is [System.Management.Automation.Language.ConstantExpressionAst]) {
        return ("$($Arg.Value)" -in @('0', 'False', ''))
    }
    return $false
}

# The calls in one parsed script that reach an entry point (family `helper`).
function Get-ForegroundAuditEntryCallSites {
    param(
        $Ast,
        [string[]]$Lines,
        [hashtable]$Entries,
        [string]$Key
    )
    $sites = New-Object System.Collections.ArrayList
    if ($null -eq $Entries -or $Entries.Count -eq 0) { return $sites }
    foreach ($cmd in @($Ast.FindAll({ param($n)
        $n -is [System.Management.Automation.Language.CommandAst] }, $true))) {
        $name = $cmd.GetCommandName()
        if (-not $name -or -not $Entries.ContainsKey($name)) { continue }
        $e = $Entries[$name]
        # A helper's own calls to its own entry are the helper's business.
        if ($Key -and $e.Key -and $Key -eq $e.Key) { continue }
        $off = $false
        $els = @($cmd.CommandElements)
        for ($i = 1; $i -lt $els.Count -and -not $off; $i++) {
            $el = $els[$i]
            if ($el -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
            if (@($e.Unless) -notcontains $el.ParameterName) { continue }
            $arg = $el.Argument
            if ($null -eq $arg -and ($i + 1) -lt $els.Count -and
                $els[$i + 1] -isnot [System.Management.Automation.Language.CommandParameterAst]) {
                $arg = $els[$i + 1]
            }
            if ($null -eq $arg -or -not (Test-ForegroundAuditNullArg $arg)) { $off = $true }
        }
        if ($off) { continue }
        $ln = $cmd.Extent.StartLineNumber
        $marked = $false
        foreach ($j in @(($ln - 1), ($ln - 2))) {
            if ($j -ge 0 -and $j -lt $Lines.Count -and $Lines[$j] -match '#\s*input-desktop-call:\s*\S') { $marked = $true }
        }
        if ($marked) { continue }
        $from = if ($e.Key) { $e.Key } else { 'a lib\ helper' }
        [void]$sites.Add([pscustomobject]@{
            Line   = $ln
            What   = "$name ($from)"
            Family = 'helper'
        })
    }
    return $sites
}

# ---------------------------------------------------------------------------
# Grab sites in one script.
# ---------------------------------------------------------------------------
function Get-ForegroundAuditSites {
    <#
      -Entries  (T2730) a Function -> entry table (ConvertTo-ForegroundAuditEntryTable);
                a call to one is a `helper` site. -Key is this file's key, so a
                helper's calls to its own entries are not counted.
    #>
    param(
        [string]$Path,
        [string[]]$Text,
        [hashtable]$Entries,
        [string]$Key
    )
    $sites = New-Object System.Collections.ArrayList
    $tokens = $null
    $errors = $null
    # Parse the source string we hold, never the file directly, so token offsets
    # index the same string the screen-DC pass scrubs and scans.
    $src = if ($null -ne $Text) { $Text -join "`n" } else { Get-Content -Raw -LiteralPath $Path }
    if ($null -eq $src) { $src = '' }
    $ast = [System.Management.Automation.Language.Parser]::ParseInput(
        $src, [ref]$tokens, [ref]$errors)

    # Family 1 - one identifier, one token.
    $pattern = Get-ForegroundAuditPattern
    foreach ($tok in $tokens) {
        if ($tok.Kind -eq 'Comment') { continue }
        $body = Remove-ForegroundAuditEmbeddedComments $tok.Text
        foreach ($m in [regex]::Matches($body, $pattern)) {
            # A here-string starts many lines above its match; report where the
            # call actually is, so the finding is something you can go and read.
            $before = $body.Substring(0, $m.Index)
            $line = $tok.Extent.StartLineNumber +
                ([regex]::Matches($before, "`n")).Count
            [void]$sites.Add([pscustomobject]@{
                Line   = $line
                What   = $m.Value
                Family = 'foreground'
            })
        }
    }

    # Family 2 - a call site that spans tokens, so it is matched over the whole
    # source with the comments blanked out rather than token by token.
    $live = Get-ForegroundAuditLiveText $src $tokens
    foreach ($m in [regex]::Matches($live, (Get-ForegroundAuditScreenDcPattern))) {
        $line = 1 + ([regex]::Matches($live.Substring(0, $m.Index), "`n")).Count
        [void]$sites.Add([pscustomobject]@{
            Line   = $line
            What   = ($m.Value -replace '\s+', '')
            Family = 'screen-dc'
        })
    }

    foreach ($cmd in @($ast.FindAll({ param($n)
        $n -is [System.Management.Automation.Language.CommandAst] }, $true))) {
        if ($cmd.GetCommandName() -ne 'New-TestDesktop') { continue }
        foreach ($el in $cmd.CommandElements) {
            if ($el -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
            if ($el.ParameterName -ne 'Interactive') { continue }
            $arg = $el.Argument
            $hardcoded = $false
            if ($null -eq $arg) { $hardcoded = $true }
            elseif ($arg -is [System.Management.Automation.Language.VariableExpressionAst]) {
                # `-Interactive:$true` pins it; `-Interactive:$Interactive` forwards.
                if ($arg.VariablePath.UserPath -eq 'true') { $hardcoded = $true }
            } elseif ($arg -is [System.Management.Automation.Language.ConstantExpressionAst]) {
                if ("$($arg.Value)" -eq '1' -or "$($arg.Value)" -eq 'True') { $hardcoded = $true }
            }
            if ($hardcoded) {
                [void]$sites.Add([pscustomobject]@{
                    Line   = $el.Extent.StartLineNumber
                    What   = 'New-TestDesktop -Interactive'
                    Family = 'foreground'
                })
            }
        }
    }

    foreach ($s in @(Get-ForegroundAuditEntryCallSites -Ast $ast -Lines ($src -split "`r?`n") -Entries $Entries -Key $Key)) {
        [void]$sites.Add($s)
    }

    return $sites
}

# ---------------------------------------------------------------------------
# The presence gate (T1795). A declared input-desktop script runs on the user's
# real screen, so before it starts anything it must ask lib\UserPresence.ps1
# whether a person is using that screen - `Assert-UserAbsent` directly, or
# `Assert-TestDesktopCapability -Interactive`, which asks it first (T1794). A
# declared script without either is how 2026-09-27 happened: the declaration
# said the script COULD use the screen and nothing asked whether it SHOULD.
# Read off the AST, so a gate named in a comment or a string does not count.
# ---------------------------------------------------------------------------
function Test-ForegroundAuditPresenceGate {
    param(
        [string]$Path,
        [string[]]$Text
    )
    $src = if ($null -ne $Text) { $Text -join "`n" } else { Get-Content -Raw -LiteralPath $Path }
    if ($null -eq $src) { return $false }
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($src, [ref]$tokens, [ref]$errors)
    foreach ($cmd in @($ast.FindAll({ param($n)
        $n -is [System.Management.Automation.Language.CommandAst] }, $true))) {
        $name = $cmd.GetCommandName()
        if ($name -eq 'Assert-UserAbsent') { return $true }
        if ($name -ne 'Assert-TestDesktopCapability') { continue }
        foreach ($el in $cmd.CommandElements) {
            if ($el -is [System.Management.Automation.Language.CommandParameterAst] -and
                $el.ParameterName -eq 'Interactive') { return $true }
        }
    }
    return $false
}

# ---------------------------------------------------------------------------
# The analyzer. One object per finding; an empty result is a clean suite.
# ---------------------------------------------------------------------------
function Get-ForegroundAuditFindings {
    <#
      -Files       the scripts to score (paths). Defaults to `$Root\*.ps1`.
      -Root        the acceptance directory (`test\win32`).
      -Declared    override the declaration list, for the self-test.
      -Partial     -Files is a SUBSET of the suite (a scoped sweep, T1969): a
                   declaration naming a script outside it is not judged, since
                   that script is unchanged since the floor last read it.
    #>
    param(
        [string]$Root,
        [string[]]$Files,
        [object[]]$Declared,
        [switch]$Partial
    )
    $findings = New-Object System.Collections.ArrayList

    if ($null -eq $Declared) {
        $harness = Join-Path $Root 'lib\TestDesktop.ps1'
        if (-not (Test-Path -LiteralPath $harness)) {
            [void]$findings.Add([pscustomobject]@{
                Path = $harness; Line = 0; Kind = 'malformed-declaration'
                Detail = 'the harness that holds the declaration list is missing' })
            return $findings
        }
        $Declared = @(Get-ForegroundAuditDeclarations -Path $harness)
    }
    $Declared = @($Declared)

    foreach ($d in ($Declared | Where-Object { $_.Malformed })) {
        [void]$findings.Add([pscustomobject]@{
            Path = 'lib\TestDesktop.ps1'; Line = $d.Line; Kind = 'malformed-declaration'
            Detail = "cannot read this declaration; expected '<script>.ps1 -- <reason>', got '$($d.Reason)'" })
    }
    $good = @($Declared | Where-Object { -not $_.Malformed })
    if ($good.Count -eq 0) {
        [void]$findings.Add([pscustomobject]@{
            Path = 'lib\TestDesktop.ps1'; Line = 0; Kind = 'malformed-declaration'
            Detail = 'the declaration list is empty - every grab site would read as undeclared' })
    }

    if ($null -eq $Files) {
        # Top level AND lib\ (T780) - a harness helper can make every one of its
        # consumers input-desktop-only, so the site has to be in a swept file.
        $Files = @(foreach ($d in @($Root, (Join-Path $Root 'lib'))) {
            if (Test-Path -LiteralPath $d) {
                Get-ChildItem -LiteralPath $d -Filter *.ps1 -File |
                    ForEach-Object { $_.FullName }
            }
        })
    }

    # T2730: the entry points lib\ helpers name. Read from every lib\ file under
    # $Root, not only the ones in -Files: a scoped sweep of one changed caller
    # still has to know what that caller's helper calls reach.
    $entryFiles = @{}
    foreach ($f in @($Files)) { $entryFiles[[System.IO.Path]::GetFullPath($f)] = $true }
    if (-not [string]::IsNullOrWhiteSpace($Root) -and (Test-Path -LiteralPath (Join-Path $Root 'lib'))) {
        foreach ($lf in @(Get-ChildItem -LiteralPath (Join-Path $Root 'lib') -Filter *.ps1 -File)) {
            $entryFiles[$lf.FullName] = $true
        }
    }
    $inSweep = @{}
    foreach ($f in @($Files)) { $inSweep[[System.IO.Path]::GetFullPath($f)] = $true }
    $allEntries = New-Object System.Collections.ArrayList
    foreach ($ef in $entryFiles.Keys) {
        if (Test-ForegroundAuditExempt -Path $ef) { continue }
        $ek = Get-ForegroundAuditKey -Path $ef -Root $Root
        foreach ($e in @(Get-ForegroundAuditEntryDecls -Path $ef -Key $ek)) {
            [void]$allEntries.Add($e)
            # Judge the entry line only where the file itself is being read.
            if ($Partial -and -not $inSweep.ContainsKey($ef)) { continue }
            if ($ek -notmatch '^lib[\\/]') {
                [void]$findings.Add([pscustomobject]@{
                    Path = $ef; Line = $e.Line; Kind = 'malformed-declaration'
                    Detail = "'# input-desktop-entry:' is only honoured under lib\; an acceptance script is declared in lib\TestDesktop.ps1" })
            } elseif ($e.Malformed) {
                [void]$findings.Add([pscustomobject]@{
                    Path = $ef; Line = $e.Line; Kind = 'malformed-declaration'
                    Detail = "cannot read this entry; expected '<Function> [unless -Param[, -Param]] -- <reason>', got '$($e.Reason)'" })
            } elseif (-not $e.Defined) {
                [void]$findings.Add([pscustomobject]@{
                    Path = $ef; Line = $e.Line; Kind = 'stale-declaration'
                    Detail = "$ek names input-desktop entry '$($e.Function)' but defines no such function" })
            }
        }
    }
    $entryTable = ConvertTo-ForegroundAuditEntryTable $allEntries

    $grabbers = @{}
    foreach ($f in $Files) {
        $name = Get-ForegroundAuditKey -Path $f -Root $Root
        $inLib = $name -match '^lib[\\/]'
        if (Test-ForegroundAuditExempt -Path $f) { continue }
        $helper = Test-ForegroundAuditHelperMarker -Path $f
        $sites = @(Get-ForegroundAuditSites -Path $f -Entries $entryTable -Key $name)
        if ($sites.Count -eq 0) {
            if ($helper -and $inLib) {
                [void]$findings.Add([pscustomobject]@{
                    Path = $f; Line = 0; Kind = 'stale-declaration'
                    Detail = "$name is marked '# input-desktop-helper:' but holds no input-desktop site; drop the marker" })
            }
            continue
        }
        # A marked helper states its intent on one findable line, and that IS
        # the exemption. Outside lib\ the marker means nothing: an acceptance
        # script is declared in lib\TestDesktop.ps1 or it is a finding.
        if ($helper -and $inLib) { continue }
        $grabbers[$name] = $sites
        $decl = @($good | Where-Object { $_.Script -eq $name })
        if ($decl.Count -eq 0 -and $helper) {
            $first = @($sites | Sort-Object Line)[0]
            [void]$findings.Add([pscustomobject]@{
                Path = $f; Line = $first.Line; Kind = 'undeclared'
                Detail = "takes the input desktop ($($first.What)) and carries '# input-desktop-helper:', which is only honoured under lib\; declare it in lib\TestDesktop.ps1 instead" })
        } elseif ($decl.Count -eq 0) {
            # Two patterns run over each token, so appended order is not line
            # order; point the finding at the earliest site so it is something
            # you can go and read.
            $first = @($sites | Sort-Object Line)[0]
            $how = if ($first.Family -eq 'screen-dc') {
                "reads the composited screen ($($first.What)), which only exists on the input desktop"
            } elseif ($first.Family -eq 'helper') {
                "reaches the input desktop through $($first.What), a named input-desktop entry point"
            } else {
                "takes the input desktop ($($first.What))"
            }
            [void]$findings.Add([pscustomobject]@{
                Path = $f; Line = $first.Line; Kind = 'undeclared'
                Detail = "$how and is not declared in lib\TestDesktop.ps1" })
        } elseif (-not $inLib -and -not (Test-ForegroundAuditPresenceGate -Path $f)) {
            # Declared, so it MAY use the real screen - but it never asks whether
            # somebody is using it right now (T1795). lib\ helpers are exempt:
            # the script that calls one is the thing that gates.
            [void]$findings.Add([pscustomobject]@{
                Path = $f; Line = 0; Kind = 'ungated'
                Detail = "$name is declared input-desktop but never asks whether a person is using the box; call Assert-UserAbsent (lib\UserPresence.ps1) or Assert-TestDesktopCapability -Interactive before it starts anything" })
        }
    }

    foreach ($d in $good) {
        if ($grabbers.ContainsKey($d.Script)) { continue }
        $exists = $null -ne ($Files | Where-Object {
            (Get-ForegroundAuditKey -Path $_ -Root $Root) -eq $d.Script })
        if ($Partial -and -not $exists) { continue }
        $why = if ($exists) { 'no longer needs the input desktop' } else { 'no longer exists' }
        [void]$findings.Add([pscustomobject]@{
            Path = 'lib\TestDesktop.ps1'; Line = $d.Line; Kind = 'stale-declaration'
            Detail = "$($d.Script) is declared interactive-by-design but $why" })
    }

    return $findings
}

# Every kind is the defect here - there is no reported-but-unenforced tier.
function Get-ForegroundAuditHardKinds {
    return @('undeclared', 'stale-declaration', 'malformed-declaration', 'ungated')
}

function Get-ForegroundAuditSweep([string]$Root) {
    return @(Get-ForegroundAuditFindings -Root $Root)
}
