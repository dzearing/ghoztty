# T468 acceptance: a `--command=` pane must land at a LIVE shell.
#
# docs/claude/cli.md's `--shell` table is the contract: "the shell stays alive after the
# command in every case" - `cmd /K`, `pwsh -NoExit -Command`, and for a posix
# shell `-lic "<cmd>; exec <shell> -li"`. What actually happened was
#
#     KA-MARKER
#     Process exited. Press any key to close the terminal.
#
# and a pane `+send-keys` could not drive at all, which is every documented
# `--command=` workflow (docs/claude/cli.md's own three-pane example makes three dead
# panes) and the reason `conformance.ps1` S8.5 failed.
#
# The cause was NOT the wrap table, which was correct and unit-tested. It was
# that the table was only applied on the plain-ConPTY path, and with
# `session-persistence` on - the default - every local pane is agent-backed
# instead. That path forwarded the command as a RAW string in `OPEN.command`,
# and the agent synthesized `cmd.exe /c <cmd>`, which exits. The keep-alive
# convention is spelled in ARGV on Windows and argv cannot ride a command
# string, so the fix sends the wrapped invocation as `OPEN.argv`.
#
#   powershell -NoProfile -File test\win32\ipc-command-keepalive.ps1
#
# @parallel-unsafe - arm L ("+split -e: the spaced argument arrived as one
# word") went red beside three other scripts and green alone (T4016's due
# sweep, 2026-12-02): it reads the pane before a loaded box has echoed it.
#
# Arms - each is "the command ran" AND "the pane is still alive afterwards",
# because either half alone passes on a broken build (a dead pane still shows
# the command's output above the tombstone line):
#   A  `+new-window --command=` on the default shell (cmd.exe)
#   B  ... `--shell=powershell.exe`
#   C  ... `--shell=<git-bash>` (the posix `-lic ...; exec` row)
#   D  `+split --command=`
#   E  `+new-window --split=right --split-command=` (the inline split)
#   F  `--shell=pwsh.exe` / `nu.exe` when installed on this box, else SKIP
#   I  `--shell=wsl.exe` (T656). This row was the odd one out: `wsl -- <cmd>`
#      hands the rest of the WINDOWS command line to the distro's shell as
#      written, so the quoting Windows applies to a spaced argument survived
#      into the distro and bash answered `command not found` naming the whole
#      line. It is now `wsl -e /bin/sh -lic "<cmd>; exec \"$SHELL\" -li"`, so
#      the arm asserts the marker, the ABSENCE of `command not found`, and a
#      live prompt afterwards like every other flavor.
#   J  T1601: a `--command=` that QUOTES a path with a space in it. The
#      contract is that the value is the command line the pane's shell runs,
#      quoted the way you would quote it at that shell's prompt - and under the
#      DEFAULT shell (cmd.exe) there was no working form at all: the whole
#      value went to `CommandCore` as one argv element, CRT quoting rendered
#      the inner quotes as `\"`, and cmd has no backslash escape, so the pane
#      ran nothing. Sent with byte-exact argv (`Invoke-NativeExact`), because
#      PowerShell 5.1 strips those quotes on the way out and the unquoted form
#      is not the thing under test - which is exactly how the soak (T782)
#      passed over this for weeks.
# Controls, which must hold in BOTH builds:
#   G  the `--command=` pane really is agent-backed (`session_id` in
#      `+list --json`). Without this the whole file goes vacuous the day
#      persistence is off by default - it would then exercise the path that
#      was never broken and still report ALL PASS.
#
#      T1609: this arm used to read the `+list` snapshot taken the instant
#      `+new-window` returned, and the pane's session id is published 250-800ms
#      AFTER that (measured on box over nine cold-start runs) - so the control
#      scored red four runs in five while the pane was agent-backed the whole
#      time. It POLLS now, which is also what makes it a control rather than a
#      coin flip: a plain-ConPTY pane never publishes one, so the wait times
#      out and the arm goes red.
#   G2 the control-of-the-control (T1133: a check that has never been observed
#      failing is indistinguishable from one that cannot fail). A SECOND app
#      instance on its own pipe, launched `--session-persistence=false`, opens
#      the same `--command=` pane: it runs the command and stays alive, and it
#      carries NO session_id after the same wait arm G gets. That is arm G
#      being watched score red for the reason it exists - "persistence is off"
#      - rather than being trusted to.
#   K  T1665: `--shell=` with NO `--command` opens THAT shell. With
#      `session-persistence` off the exec path only ever read `--shell` to wrap
#      a command, so `+new-window --shell=powershell.exe` quietly opened cmd.exe;
#      and on the agent path `+split --shell=` alone took the "nothing explicit,
#      inherit" shortcut and was dropped the same way. Probed by typing an
#      expression only PowerShell evaluates (cmd echoes it back as an error), so
#      the pane's shell is measured rather than inferred from its title.
#   H  `-e` is NOT keep-alived. `-e` means "exec exactly this"; widening the
#      wrap to it would be a different defect, so the tombstone line is the
#      CORRECT outcome there.
#
# Runs on a BACKGROUND Win32 desktop (test/win32/lib/TestDesktop.ps1) so it
# never takes the user's foreground.
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [switch]$Interactive
)

$ErrorActionPreference = 'Continue'
$script:failures = 0
$tmp = Join-Path $env:TEMP "ghoztty-cmd-keepalive-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
$env:GHOZTTY_PIPE_SUFFIX = "-cmdkeepalive$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
# T1601 arm J: byte-exact argv, so the quotes in a `--command=` reach the CLI.
. (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'scripts\lib\NativeArgv.ps1')
# T1751: arm I asks whether WSL is already up, and never starts it.
. (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'scripts\lib\WslState.ps1')
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
# T271/T1768: the shared scorer arms the run, so the guard stamp below is
# refused when the body unwound or asserted nothing.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
$script:passes = 0

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
function AssertAlways($name, $cond) { Assert $name $cond }
function Skip($name, $why) { $script:skipped++; "  SKIP $name - $why" }

# `ghoztty +verb > file` from PowerShell writes 0 bytes (T245); go through cmd.
function Invoke-Ghoztty([string]$ArgLine, [string]$OutFile) {
    cmd /c "`"$Exe`" $ArgLine > `"$OutFile`" 2>&1" | Out-Null
    $code = $LASTEXITCODE
    $text = ''
    try { $text = Get-Content $OutFile -Raw } catch { }
    if ($null -eq $text) { $text = '' }
    [pscustomobject]@{ Code = $code; Text = $text }
}

function Get-ListJson {
    cmd /c "`"$Exe`" +list --json > `"$tmp\list.json`" 2>&1" | Out-Null
    try { Get-Content "$tmp\list.json" -Raw | ConvertFrom-Json } catch { $null }
}
function Get-Leaves($node) {
    if ($null -eq $node) { return @() }
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    @(Get-Leaves $node.left) + @(Get-Leaves $node.right)
}
function Get-WindowLeaves($target) {
    $j = Get-ListJson
    if ($null -eq $j) { return @() }
    $win = $j.data.windows | Where-Object { $_.target -eq $target }
    if ($null -eq $win) { return @() }
    @(Get-Leaves $win.tabs[0].splits)
}

# The session id of a window's FIRST pane, polled (T1609). Since T1612
# `+new-window` answers only once the pane's session is bound, so the first
# poll normally has it; the poll stays because the wait is bounded, and an
# empty return means it never appeared within $TimeoutSec - which for a
# plain-ConPTY pane is never, and is how arm G scores red.
function Wait-SessionId($Target, $TimeoutSec = 15) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $l = @(Get-WindowLeaves $Target)
        if ($l.Count -ge 1 -and -not [string]::IsNullOrEmpty($l[0].session_id)) {
            return $l[0].session_id
        }
        Start-Sleep -Milliseconds 250
    }
    return ''
}

# T1665: is the shell in this pane PowerShell? Types an expression only
# PowerShell evaluates to the marker: the command line holds 'KA','SHOK' apart,
# so KASHOK on screen is OUTPUT - cmd.exe never prints it. (A "cmd said 'is not
# recognized'" check was tried and dropped: in a narrow split the error wraps,
# and it passed over a cmd pane on the pre-fix build.)
function Test-PaneIsPowerShell($Label, $Pane) {
    Invoke-Ghoztty "+send-keys --target=$Pane `"[string]::Concat('KA','SHOK')`" Enter" "$tmp\keys-sh.txt" | Out-Null
    $tail = Wait-Read $Pane 'KASHOK\s*[\r\n]'
    Assert "$Label the pane runs the --shell it asked for (PowerShell evaluated the probe)" (
        $tail -match 'KASHOK\s*[\r\n]')
    if ($tail -notmatch 'KASHOK\s*[\r\n]') {
        "    pane tail:"; ($tail -split "`n" | Select-Object -Last 8) | ForEach-Object { "      $_" }
    }
}

# Poll a pane until `$Pattern` shows up, then return the whole tail. Polling
# rather than sleeping because a shell's startup cost varies by flavor (wsl and
# git-bash are seconds slower than cmd) and a fixed sleep would either be flaky
# or make the file crawl.
function Wait-Read($name, $Pattern, $TimeoutSec = 25) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $last = ''
    while ((Get-Date) -lt $deadline) {
        $r = Invoke-Ghoztty "+read --name=$name --lines=40" "$tmp\read.txt"
        $last = $r.Text
        if ($r.Code -eq 0 -and $last -match $Pattern) { return $last }
        Start-Sleep -Milliseconds 400
    }
    return $last
}

# The whole assertion for one flavor, in the order that makes a broken build
# fail on the RIGHT line: the command ran, the pane did not die, and it still
# accepts input.
function Test-KeepAlive($Label, $Pane, $Marker, $TimeoutSec = 25) {
    $tail = Wait-Read $Pane ([regex]::Escape($Marker)) $TimeoutSec
    Assert "$Label the command ran" ($tail -match [regex]::Escape($Marker))
    Assert "$Label the pane did not exit (no 'Process exited' tombstone)" (
        $tail -notmatch 'Process exited')
    # T1751: the wait is for the probe's OUTPUT - the probe alone on a line - not
    # for the probe text. The old wait matched the echoed command line itself
    # (`... echo ALIVEX` + newline), so it returned the instant the keys were
    # echoed and, on a shell slower to answer than to echo (git-bash, wsl), read
    # the tail before the output line existed: one hit, FAIL, over a live pane.
    $probe = "ALIVE$($Marker)"
    $outLine = "(?m)^\s*$([regex]::Escape($probe))\s*$"
    # And the posix rows `exec <shell> -li` right after the command, so the
    # probe can be typed while the login shell is still starting and be dropped
    # with the handover. Type it again once if half the wait passes without an
    # answer: only a shell that RAN the echo prints the bare probe line, so a
    # retry cannot make a dead pane pass.
    $half = [Math]::Max(5, [int]($TimeoutSec / 2))
    $sent = 0
    $after = ''
    while ($sent -lt 2 -and $after -notmatch $outLine) {
        Invoke-Ghoztty "+send-keys --target=$Pane `"echo $probe`" Enter" "$tmp\keys.txt" | Out-Null
        $sent++
        $after = Wait-Read $Pane $outLine $half
    }
    $ok = ($after -match $outLine)
    Assert "$Label +send-keys runs in the pane afterwards" $ok
    if ($ok -and $sent -gt 1) { "    (probe answered on the second send - the first was typed before the shell was reading)" }
    if (-not $ok) {
        "    pane tail:"; ($after -split "`n" | Select-Object -Last 8) | ForEach-Object { "      $_" }
    }
}

Reset-GhozttyTestState -Exe $Exe -SettleMs 1000 | Out-Null

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
try {
    "== setup: launch the debug build on the background desktop"
    # persistence: on (default) - the keep-alive path under test is the agent-backed one (T468).
    $app = Start-OnTestDesktop -Exe $Exe -StdErr (Join-Path $tmp 'app.err')
    $hwnd = Wait-TestWindow -ProcessId $app.Pid
    if ($hwnd -eq [IntPtr]::Zero) {
        "  SETUP FAIL app window never appeared"
        exit 1
    }
    "  app pid=$($app.Pid)"

    # ------------------------------------------------------------------
    "== A: +new-window --command= on the default shell (cmd.exe)"
    # ------------------------------------------------------------------
    Invoke-Ghoztty "+new-window --target=kacmd `"--command=echo KAMARKERCMD`"" "$tmp\new-cmd.txt" | Out-Null
    $leaves = @(Get-WindowLeaves 'kacmd')
    AssertAlways "A +list reports the pane" ($leaves.Count -eq 1)
    if ($leaves.Count -eq 1) {
        Test-KeepAlive 'A cmd' $leaves[0].id 'KAMARKERCMD'

        # --------------------------------------------------------------
        "== G: control - that pane is agent-backed (the path the defect lived on)"
        # --------------------------------------------------------------
        AssertAlways "G the --command pane carries a session_id" (
            -not [string]::IsNullOrEmpty((Wait-SessionId 'kacmd')))
    }

    # ------------------------------------------------------------------
    "== B: --shell=powershell.exe"
    # ------------------------------------------------------------------
    Invoke-Ghoztty "+new-window --target=kaps --shell=powershell.exe `"--command=echo KAMARKERPS`"" "$tmp\new-ps.txt" | Out-Null
    $leaves = @(Get-WindowLeaves 'kaps')
    AssertAlways "B +list reports the pane" ($leaves.Count -eq 1)
    if ($leaves.Count -eq 1) { Test-KeepAlive 'B powershell' $leaves[0].id 'KAMARKERPS' }

    # ------------------------------------------------------------------
    "== C: --shell=<git-bash> (the posix -lic ...; exec row)"
    # ------------------------------------------------------------------
    $gitBash = 'C:\Program Files\Git\bin\bash.exe'
    if (Test-Path $gitBash) {
        Invoke-Ghoztty "+new-window --target=kagb `"--shell=$gitBash`" `"--command=echo KAMARKERGB`"" "$tmp\new-gb.txt" | Out-Null
        $leaves = @(Get-WindowLeaves 'kagb')
        AssertAlways "C +list reports the pane" ($leaves.Count -eq 1)
        if ($leaves.Count -eq 1) { Test-KeepAlive 'C git-bash' $leaves[0].id 'KAMARKERGB' }
    } else {
        Skip 'C git-bash' "not installed at $gitBash"
    }

    # ------------------------------------------------------------------
    "== D: +split --command="
    # ------------------------------------------------------------------
    Invoke-Ghoztty "+split --target=kacmd --name=kasplit `"--command=echo KAMARKERSPLIT`"" "$tmp\split.txt" | Out-Null
    Test-KeepAlive 'D +split' 'kasplit' 'KAMARKERSPLIT'

    # ------------------------------------------------------------------
    "== E: +new-window --split=right --split-command="
    # ------------------------------------------------------------------
    Invoke-Ghoztty ("+new-window --target=kainline `"--command=echo KAMARKERFIRST`" " +
        "--split=right `"--split-command=echo KAMARKERINLINE`"") "$tmp\new-inline.txt" | Out-Null
    $leaves = @(Get-WindowLeaves 'kainline')
    AssertAlways "E the inline split produced two panes" ($leaves.Count -eq 2)
    if ($leaves.Count -eq 2) {
        # The inline split pane is the one whose tail carries its own marker;
        # find it rather than assuming a side (the tree order is not the
        # contract this file is testing).
        $inline = $null
        foreach ($leaf in $leaves) {
            $t = Invoke-Ghoztty "+read --name=$($leaf.id) --lines=40" "$tmp\read-inline.txt"
            if ($t.Text -match 'KAMARKERINLINE') { $inline = $leaf; break }
        }
        AssertAlways "E the inline split pane ran its command" ($null -ne $inline)
        if ($inline) { Test-KeepAlive 'E --split-command' $inline.id 'KAMARKERINLINE' }
    }

    # ------------------------------------------------------------------
    "== F: pwsh / nu, when this box has them"
    # ------------------------------------------------------------------
    foreach ($flavor in @(
            @{ Exe = 'pwsh.exe'; Target = 'kapwsh'; Marker = 'KAMARKERPWSH' },
            @{ Exe = 'nu.exe'; Target = 'kanu'; Marker = 'KAMARKERNU' })) {
        $found = Get-Command $flavor.Exe -ErrorAction SilentlyContinue
        if (-not $found) { Skip "F $($flavor.Exe)" 'not installed on this box'; continue }
        Invoke-Ghoztty ("+new-window --target=$($flavor.Target) --shell=$($flavor.Exe) " +
            "`"--command=echo $($flavor.Marker)`"") "$tmp\new-$($flavor.Target).txt" | Out-Null
        $leaves = @(Get-WindowLeaves $flavor.Target)
        AssertAlways "F $($flavor.Exe) +list reports the pane" ($leaves.Count -eq 1)
        if ($leaves.Count -eq 1) { Test-KeepAlive "F $($flavor.Exe)" $leaves[0].id $flavor.Marker }
    }

    # ------------------------------------------------------------------
    "== I: --shell=wsl.exe (T656 - the argv row, not a command-string row)"
    # ------------------------------------------------------------------
    # Gate on a distro that is already RUNNING, not on wsl.exe existing (the exe
    # ships with Windows and answers with nothing installed). It used to be gated
    # on `wsl -e /bin/true`, which BOOTS the VM - and Windows scripts never start
    # WSL (CLAUDE.md, T1751). Asking the distro table starts nothing.
    if (-not (Test-WslDefaultDistroRunning)) {
        Skip 'I wsl.exe' (Get-WslSkipReason)
    } else {
        Invoke-Ghoztty "+new-window --target=kawsl --shell=wsl.exe `"--command=echo KAMARKERWSL`"" "$tmp\new-wsl.txt" | Out-Null
        $leaves = @(Get-WindowLeaves 'kawsl')
        AssertAlways "I +list reports the pane" ($leaves.Count -eq 1)
        if ($leaves.Count -eq 1) {
            # A cold distro takes seconds to boot before the marker can appear.
            Test-KeepAlive 'I wsl' $leaves[0].id 'KAMARKERWSL' 60
            # The defect's exact signature, asserted apart from the marker: a
            # broken build printed `command not found` naming the whole command
            # line, which no amount of "the pane is alive" would catch.
            $tail = Invoke-Ghoztty "+read --name=$($leaves[0].id) --lines=40" "$tmp\read-wsl.txt"
            Assert "I the command was not swallowed as one quoted word" (
                $tail.Text -notmatch 'command not found')
        }
    }

    # ------------------------------------------------------------------
    "== J: --command= that quotes a path with a space in it (T1601)"
    # ------------------------------------------------------------------
    # The acceptance the task names: a split whose `--command=` runs a script
    # from a path with a space. The script is what proves the quoting survived
    # - a path that got split at the space cannot run it at all.
    $spaceDir = Join-Path $tmp 'a space dir'
    New-Item -ItemType Directory -Force $spaceDir | Out-Null
    $spaceScript = Join-Path $spaceDir 'marker.ps1'
    Set-Content -Encoding ascii -Path $spaceScript -Value "Write-Host 'KAMARKERQUOTED'"
    $null = Invoke-NativeExact -FilePath $Exe -Arguments @(
        '+split', '--target=kacmd', '--name=kaquoted', '--direction=down',
        "--command=powershell -nop -ExecutionPolicy Bypass -File `"$spaceScript`"")
    Test-KeepAlive 'J quoted path' 'kaquoted' 'KAMARKERQUOTED' 40
    # The broken build's exact signature, asserted apart from the marker: the
    # child got a literal quote glued into the path and split it at the space.
    $jTail = Invoke-Ghoztty "+read --name=kaquoted --lines=40" "$tmp\read-quoted.txt"
    Assert "J the path was not split at its space" (
        $jTail.Text -notmatch 'Illegal characters in path')

    # The other half of the contract, and the cheaper one to read: quoting
    # inside the value is the pane shell's to interpret, so cmd must receive
    # real quotes rather than the `\"` CRT writes. A broken build echoes the
    # backslashes back.
    $null = Invoke-NativeExact -FilePath $Exe -Arguments @(
        '+split', '--target=kacmd', '--name=kaquotecho', '--direction=right',
        '--command=echo "KAQ & UOTE"')
    $echoTail = Wait-Read 'kaquotecho' 'KAQ & UOTE'
    Assert "J a quoted operator reaches the shell as data" (
        $echoTail -match 'KAQ & UOTE')
    Assert "J the shell did not see CRT backslash escapes" (
        $echoTail -notmatch '\\"KAQ')

    # ------------------------------------------------------------------
    "== K: +split --shell= alone, persistence on (T1665)"
    # ------------------------------------------------------------------
    # The agent-backed first pane always honoured a bare --shell; its +split
    # sibling did not, because --shell alone took the inherit shortcut.
    Invoke-Ghoztty "+split --target=kacmd --name=kashsplit --direction=down --shell=powershell.exe" "$tmp\split-sh.txt" | Out-Null
    Test-PaneIsPowerShell 'K +split (persistence on)' 'kashsplit'

    # ------------------------------------------------------------------
    "== H: control - -e is NOT keep-alived (it means 'exec exactly this')"
    # ------------------------------------------------------------------
    Invoke-Ghoztty "+new-window --target=kaexec -e cmd /c `"echo KAMARKEREXEC`"" "$tmp\new-exec.txt" | Out-Null
    $leaves = @(Get-WindowLeaves 'kaexec')
    AssertAlways "H +list reports the -e pane" ($leaves.Count -eq 1)
    if ($leaves.Count -eq 1) {
        $tail = Wait-Read $leaves[0].id 'Process exited'
        AssertAlways "H the -e command ran" ($tail -match 'KAMARKEREXEC')
        AssertAlways "H the -e pane exits with its command (no wrap imposed)" (
            $tail -match 'Process exited')
        if ($tail -notmatch 'Process exited') {
            "    pane tail:"; ($tail -split "`n" | Select-Object -Last 8) | ForEach-Object { "      $_" }
        }
    }

    # ------------------------------------------------------------------
    "== L: -e words holding a space reach the program intact (T3402)"
    # ------------------------------------------------------------------
    # The agent used to receive `-e` as ONE joined string and run it
    # `cmd /c <string>`, so a word with a space - a path under a spaced
    # directory, an argument meant as one - arrived as several. Both halves are
    # asserted: the script at a spaced path RAN (a split path cannot), and its
    # one spaced argument arrived as ONE parameter (`[$a]` brackets it, so a
    # split argument prints `[two]`). Byte-exact argv, so PowerShell 5.1 does
    # not re-split the words on the way to the CLI either.
    $argScript = Join-Path $spaceDir 'echo arg.ps1'
    Set-Content -Encoding ascii -Path $argScript -Value 'param($a) Write-Host "KAMARKERESP[$a]"'
    $null = Invoke-NativeExact -FilePath $Exe -Arguments @(
        '+new-window', '--target=kaespace', '-e',
        'powershell.exe', '-nop', '-ExecutionPolicy', 'Bypass', '-File', $argScript, 'two words')
    $leaves = @(Get-WindowLeaves 'kaespace')
    AssertAlways "L +list reports the -e pane" ($leaves.Count -eq 1)
    if ($leaves.Count -eq 1) {
        $lTail = Wait-Read $leaves[0].id 'KAMARKERESP\[' 40
        Assert "L the script at a spaced path ran" ($lTail -match 'KAMARKERESP\[')
        Assert "L the spaced argument arrived as one word" ($lTail -match 'KAMARKERESP\[two words\]')
        Assert "L the -e pane is agent-backed (the path the defect lived on)" (
            -not [string]::IsNullOrEmpty((Wait-SessionId 'kaespace')))
        if ($lTail -notmatch 'KAMARKERESP\[two words\]') {
            "    pane tail:"; ($lTail -split "`n" | Select-Object -Last 8) | ForEach-Object { "      $_" }
        }
    }
    # The same through `+split -e`, the second handler that joined the words.
    $null = Invoke-NativeExact -FilePath $Exe -Arguments @(
        '+split', '--target=kacmd', '--name=kaespsplit', '--direction=up', '-e',
        'powershell.exe', '-nop', '-ExecutionPolicy', 'Bypass', '-File', $argScript, 'split words')
    $lsTail = Wait-Read 'kaespsplit' 'KAMARKERESP\[' 40
    Assert "L +split -e: the spaced argument arrived as one word" (
        $lsTail -match 'KAMARKERESP\[split words\]')
    if ($lsTail -notmatch 'KAMARKERESP\[split words\]') {
        "    pane tail:"; ($lsTail -split "`n" | Select-Object -Last 8) | ForEach-Object { "      $_" }
    }

    # ------------------------------------------------------------------
    "== G2: control-of-the-control - persistence OFF, same pane, NO session_id"
    # ------------------------------------------------------------------
    # Arm G is the thing keeping this whole file honest, so it does not get to
    # be trusted: a second app instance, on its OWN pipe so it is addressable
    # apart from the one under test, runs with `session-persistence` off - the
    # exact future arm G exists to notice. Its `--command=` pane must still run
    # the command and stay alive (so "no session_id" cannot be read as "no
    # pane"), and must still be carrying no session id after the same wait arm
    # G gets.
    $mainSuffix = $env:GHOZTTY_PIPE_SUFFIX
    $env:GHOZTTY_PIPE_SUFFIX = "$mainSuffix-noagent"
    try {
        $app2 = Start-OnTestDesktop -Exe $Exe `
            -Arguments @('--session-persistence=false') `
            -StdErr (Join-Path $tmp 'app2.err')
        $hwnd2 = Wait-TestWindow -ProcessId $app2.Pid
        AssertAlways "G2 the persistence-off app started" ($hwnd2 -ne [IntPtr]::Zero)
        if ($hwnd2 -ne [IntPtr]::Zero) {
            Invoke-Ghoztty ("+new-window --target=kanoagent " +
                "`"--command=echo KAMARKERNOAGENT`"") "$tmp\new-noagent.txt" | Out-Null
            $leaves2 = @(Get-WindowLeaves 'kanoagent')
            AssertAlways "G2 +list reports the persistence-off pane" ($leaves2.Count -eq 1)
            if ($leaves2.Count -eq 1) {
                $tail2 = Wait-Read $leaves2[0].id 'KAMARKERNOAGENT'
                AssertAlways "G2 the persistence-off pane ran its command" (
                    $tail2 -match 'KAMARKERNOAGENT')
                AssertAlways "G2 ... and carries NO session_id, so arm G can score red" (
                    [string]::IsNullOrEmpty((Wait-SessionId 'kanoagent')))
            }

            # T1665 arm K, the exec path: --shell with no --command.
            "== K: --shell= alone, persistence OFF (T1665)"
            Invoke-Ghoztty "+new-window --target=kanoshell --shell=powershell.exe" "$tmp\new-noshell.txt" | Out-Null
            $leaves3 = @(Get-WindowLeaves 'kanoshell')
            AssertAlways "K +list reports the persistence-off --shell pane" ($leaves3.Count -eq 1)
            if ($leaves3.Count -eq 1) {
                Test-PaneIsPowerShell 'K +new-window (persistence off)' $leaves3[0].id
                Invoke-Ghoztty "+split --target=kanoshell --name=kanoshsplit --direction=right --shell=powershell.exe" "$tmp\split-noshell.txt" | Out-Null
                Test-PaneIsPowerShell 'K +split (persistence off)' 'kanoshsplit'
            }
        }
    } finally {
        $env:GHOZTTY_PIPE_SUFFIX = $mainSuffix
    }

    "== foreground"
    $fgSeen = @(Stop-TestForegroundWatch)
    $leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
    AssertAlways "the user's foreground was never taken" ($leaked.Count -eq 0)
    # The try's last statement (body-complete-audit D1): an unwind above skips
    # it, so the verdict reads DID NOT FINISH instead of green.
    Complete-TestBody
} finally {
    Reset-GhozttyTestState -Exe $Exe -SettleMs 500 | Out-Null
    if ($td) { Remove-TestDesktop $td }
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

Complete-TestBody  # T1039: the run reached the end of its body
if ($script:failures -eq 0) {
    # A clean green run stamps the covered files (T783/T1768); red stays due.
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard ipc-command-keepalive -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped ([int]$script:skipped)
