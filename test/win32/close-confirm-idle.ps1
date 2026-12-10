# @parallel-unsafe - section C counts the remote shell's descendants, and beside activity-monitor-remote (its own remote agents) it found 3 where it wants 0; green alone (T2470 recurrence, T4085 due sweep 2026-12-05).
# T41 acceptance: the close confirmation is skipped when the pane's shell is
# IDLE, and still shown when something is running under it.
#
# Why the product change exists: the core decides "a process is still running"
# from `cursorIsAtPrompt`, which is fed by the shell's OSC 133 semantic prompt
# marks. cmd.exe and stock PowerShell emit none, so on Windows the answer was
# ALWAYS "running" - closing a tab that was just cmd.exe sitting at a prompt
# asked for confirmation every time. The Windows-native tiebreaker is the
# process table: a shell with no descendants has nothing to lose.
#
# Both backends are covered, because the user runs the one this script would
# otherwise miss:
#
#   Section A - session-persistence OFF: the pane's shell is a direct child of
#     ghoztty.exe (the `exec` termio backend).
#   Section B - session-persistence ON (the DEFAULT): the shell runs under
#     ghoztty-agent.exe and the app only knows the pid the agent reports (the
#     `remote` backend, local connection). A fix that only handles `exec`
#     leaves every real user pane confirming.
#   Section C - a CROSS-MACHINE pane, dialed over TCP to a listening
#     ghoztty-agent. Here the app has no pid it may walk at all: the shell's pid
#     indexes the far machine's process table, so `Surface.shellPid` returns 0 by
#     design. The BUSY answer comes from the machine that owns the process
#     (T356): the agent samples its own table each second and pushes
#     `META{has_descendants}` on change, which the app reads synchronously at
#     close time. The agent here listens on loopback, so the same Win32_Process
#     oracle still works.
#
#     Its IDLE case is the one T1390 reversed. An idle cross-machine pane used
#     to close with no dialog, like an idle local one; it now confirms, because
#     ending a process on another machine is not the recoverable thing an idle
#     local shell is - and the confirmation offers Disconnect. Section A is the
#     discriminator: the same chord on a LOCAL idle pane still closes silently.
#
#   Section D - `confirm-close-surface = always` (T357). The user asked for a
#     confirmation unconditionally, so the shell's state is not a question we
#     get to ask: `Surface.shellIsIdle` answers FALSE on that config before it
#     ever looks at the process table, and an IDLE shell must still confirm.
#   Section E - a READ-ONLY surface (T357). Same shape, different forced
#     branch: a pane the user has marked read-only confirms whatever the
#     process table says.
#   Sections F/G - a FRESH default shell nobody has typed into (T3133), on the
#     exec and agent backends: closes with no dialog even while the process
#     table reads it busy, and asks again after one typed or +send-keys
#     character. See the comment above `Invoke-FreshSection`.
#   Sections H/I - the same fresh-shell cases with `--command=cmd.exe`, the
#     value the Settings "Shell" row writes (T3155): a picked bare shell is
#     still the default shell.
#   Section J - a RE-ATTACHED agent session (T3156): after an app-only restart
#     the pane re-attaches a live session, which is not fresh, so an untouched
#     busy shell confirms again; the same pane idle closes silently.
#
# Sections A-C prove a dialog can be ABSENT; D and E prove it is still there
# where it was never the shell's call. That pairing is the point: until T41
# every close confirmed, so a regression in the forced branches was invisible,
# and now the absence of a dialog is a normal outcome - a bug that suppressed
# `always` or read-only would look exactly like the feature working.
#
# Sections A-C run the same two cases in ONE window, busy first:
#
#   1. BUSY (`ping -n 100 127.0.0.1` running) + ctrl+w -> the confirm dialog
#      appears. This is also the POSITIVE CONTROL for case 2: it proves the
#      chord reaches the app in this window, so "no dialog" below cannot be
#      "no keystroke". Escape cancels it.
#   2. IDLE (ping stopped, shell back at its prompt) + the SAME chord -> no
#      dialog, and the window actually closes. Both halves are asserted: a
#      swallowed chord also produces no dialog.
#
# Independent oracle for the busy/idle state itself: the shell's descendants
# read straight out of Win32_Process, never from anything the app says. The
# pane's shell pid comes from `ghoztty +list --json`, and is asserted to name a
# LIVE process - on Windows the agent used to report the child's HANDLE value
# there, a number that is a pid in no process at all.
#
# Each section also runs `+list --pid=<a process inside the pane>`, the same
# shell pid read back through its other consumer (this is how a process finds
# its own pane, e.g. /reset-context) - it has no other on-box coverage.
#
# -NegativeControl inverts case 2's verdict (asserts the idle close DOES
# confirm), so a passing run proves the script discriminates.
#
# T217/T218: runs on a BACKGROUND Win32 desktop (test/win32/lib/TestDesktop.ps1)
# and never takes the user's foreground.
# T267: sets its own window size rather than inheriting whatever the last GUI
# script left in window_placement-debug.
#
#   powershell -NoProfile -File test\win32\close-confirm-idle.ps1
#
# Only touches ghoztty processes running from this repo's zig-out.
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [string]$AgentExe = '',
    [int]$Port = 0,
    [switch]$NegativeControl,
    [switch]$Interactive
)

# T351: the shared reset/kill helpers (Stop-RepoGhoztty). Dot-sourced HERE, ahead
# of any isolation setup, because it drops an inherited $GHOZTTY_IPC_SOCKET - a
# test never wants the caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\FreePort.ps1')
# T694: the port the OS just handed out, asserted free and printed, instead of a
# number this script and some other one both guessed.
$Port = Resolve-TestPort -Name 'agent' -Port $Port

$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not (Test-Path $Exe)) { $Exe = Join-Path $repo 'zig-out\bin\ghoztty.exe' }
if (-not (Test-Path $Exe)) { Write-Host "SETUP FAIL: no exe at $Exe"; exit 1 }
if (-not $AgentExe) { $AgentExe = Join-Path (Split-Path $Exe -Parent) 'ghoztty-agent.exe' }

# Isolate the IPC endpoint (inherited through CreateProcessW) so a stray
# instance on the shared pipe cannot answer our +list.
$env:GHOZTTY_PIPE_SUFFIX = "-t41$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
function Assert($cond, $name) {
    if ($cond) { Write-Host "  PASS $name"; $script:pass++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:fail++ }
}

function Stop-RepoProcesses([string[]]$Names) {
    # T351: the ghoztty halves go through the one shared, path-exact kill
    # (lib\CleanSlate.ps1) - every private copy answered "does the agent go too"
    # alone. Anything else in $Names is this script's own litter, so it stays local.
    if ($Names -contains 'ghoztty') {
        [void](Stop-RepoGhoztty -Exe $Exe -AppOnly:(-not ($Names -contains 'ghoztty-agent')) -SettleMs 0)
    }
    foreach ($name in ($Names | Where-Object { $_ -notin @('ghoztty', 'ghoztty-agent') })) {
        Get-CimInstance Win32_Process -Filter "Name='$name.exe'" | ForEach-Object {
            if ($_.ExecutablePath -and $_.ExecutablePath.StartsWith((Join-Path $repo 'zig-out'), 'OrdinalIgnoreCase')) {
                try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop } catch {}
            }
        }
    }
    Start-Sleep -Milliseconds 600
}

function Reset-AgentState {
    $dir = Get-GhozttyAgentStateDir -Root $env:LOCALAPPDATA
    foreach ($f in @('sessions.json', 'port.json')) {
        Remove-Item (Join-Path $dir $f) -ErrorAction SilentlyContinue
    }
    Remove-Item (Join-Path $dir 'rings') -Recurse -Force -ErrorAction SilentlyContinue
    # A restored layout would hand this run the previous run's panes.
    Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -ErrorAction SilentlyContinue
}

# Every live descendant pid of $Root, from the OS process table.
function Get-DescendantPids([int]$Root) {
    $all = Get-CimInstance Win32_Process | Select-Object ProcessId, ParentProcessId, Name
    $byParent = @{}
    foreach ($p in $all) {
        $key = [int]$p.ParentProcessId
        if (-not $byParent.ContainsKey($key)) { $byParent[$key] = @() }
        $byParent[$key] += $p
    }
    $out = @()
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue($Root)
    $seen = @{}
    while ($queue.Count -gt 0) {
        $cur = [int]$queue.Dequeue()
        if ($seen.ContainsKey($cur)) { continue }
        $seen[$cur] = $true
        foreach ($child in $byParent[$cur]) {
            $out += $child
            $queue.Enqueue([int]$child.ProcessId)
        }
    }
    return $out
}

# Every PTY HOLDER process this repo's build has running (T905/T909): the
# per-session `ghoztty-agent.exe --pty-host` that owns the ConPTY, the shell and
# its kill-on-close job. It is spawned to ESCAPE the agent's job, so depending on
# which escape tier won it may not be an agent descendant at all - which is why
# it is found by command line rather than by walking down from the agent.
function Get-PtyHolderPids {
    $out = @()
    $zigOut = Join-Path $repo 'zig-out'
    foreach ($p in (Get-CimInstance Win32_Process -Filter "Name='ghoztty-agent.exe'" -ErrorAction SilentlyContinue)) {
        if (-not $p.ExecutablePath) { continue }
        if (-not $p.ExecutablePath.StartsWith($zigOut, 'OrdinalIgnoreCase')) { continue }
        if ($p.CommandLine -and $p.CommandLine -match '--pty-host') { $out += [int]$p.ProcessId }
    }
    # Plain `return`, never `return ,$out`: the comma form wraps an EMPTY array
    # in a one-element array, so `@(Get-PtyHolderPids)` would count 1 holder
    # when there are none.
    return $out
}

function Wait-Descendants([int]$Root, [bool]$Want, [int]$TimeoutMs = 15000) {
    $waited = 0
    while ($waited -lt $TimeoutMs) {
        $d = @(Get-DescendantPids $Root)
        if ($Want -and $d.Count -gt 0) { return $d }
        if (-not $Want -and $d.Count -eq 0) { return @() }
        Start-Sleep -Milliseconds 400
        $waited += 400
    }
    return @(Get-DescendantPids $Root)
}

# The confirm dialog, waited for in either direction.
function Wait-Dialog([int]$gpid, [bool]$appear, [int]$timeoutMs = 3000) {
    if ($appear) { return Wait-TestWindow -ProcessId $gpid -Class 'GhozttyConfirmDialog' -TimeoutMs $timeoutMs }
    # Waiting for it to GO. Until T1527 this loop was inverted: it kept
    # polling while the dialog was ABSENT and returned the handle (a failure)
    # the moment it was still present, so every "Escape dismisses" check was a
    # single sample racing the dialog's teardown, and a clean dismissal cost
    # the whole timeout before it could answer.
    $waited = 0
    while ($true) {
        $h = Get-TestWindow -ProcessId $gpid -Class 'GhozttyConfirmDialog'
        if ($h -eq [IntPtr]::Zero) { return [IntPtr]::Zero }
        if ($waited -ge $timeoutMs) { return $h }
        Start-Sleep -Milliseconds 250
        $waited += 250
    }
}

# A confirm that never appeared, classified (T1527). The 2026-09-13 flake failed
# both `always` checks with nothing to say why; these are the states that read
# identically as "no GhozttyConfirmDialog":
#   - the window CLOSED without asking (the product skipped the confirm);
#   - the window is open and a system #32770 box is up (ConfirmDialog.zig's
#     silent MessageBoxW fallback, taken when the custom class fails);
#   - the window is open with no dialog at all (the chord never arrived).
function Write-DialogMiss([string]$Label, [int]$gpid, [IntPtr]$Top) {
    $exists = Test-TestWindowExists -Window $Top
    $visible = $exists -and (Test-TestWindowVisible -Window $Top)
    $sys = Get-TestWindow -ProcessId $gpid -Class '#32770'
    $alive = $null -ne (Get-Process -Id $gpid -ErrorAction SilentlyContinue)
    $why = if (-not $alive) { 'the app process exited' }
        elseif (-not $exists -or -not $visible) { 'the window closed WITHOUT confirming' }
        elseif ($sys -ne [IntPtr]::Zero) { 'a system #32770 box is up instead (ConfirmDialog fallback)' }
        else { 'the window is open with no dialog (chord or close never arrived?)' }
    Write-Host "       $Label dialog miss: $why (alive=$alive exists=$exists visible=$visible sys32770=$($sys -ne [IntPtr]::Zero))"
}

# The pane's shell pid, straight from the app. With session-persistence ON this
# is the pid the AGENT reported, which is the half a fix that only knows about
# direct children would get wrong.
function Get-PaneShellPid {
    $json = & $Exe +list --json 2>$null | Out-String
    if (-not $json) { return 0 }
    try { $tree = $json | ConvertFrom-Json } catch { return 0 }
    # {"type":"leaf","terminal":{...}} / {"type":"split","left":...,"right":...}
    $root = if ($tree.PSObject.Properties.Name -contains 'data') { $tree.data } else { $tree }
    foreach ($w in @($root.windows)) {
        foreach ($t in @($w.tabs)) {
            $stack = New-Object System.Collections.Stack
            $stack.Push($t.splits)
            while ($stack.Count -gt 0) {
                $n = $stack.Pop()
                if ($null -eq $n) { continue }
                if ($n.type -eq 'leaf') {
                    if ($n.terminal -and [int]$n.terminal.pid -gt 0) { return [int]$n.terminal.pid }
                } else {
                    if ($n.right) { $stack.Push($n.right) }
                    if ($n.left) { $stack.Push($n.left) }
                }
            }
        }
    }
    return 0
}

# The pid `+list --json` reports for the pane of the window registered under
# $Target, or -1 when that window/pane is not there at all. Distinct from
# `Get-PaneShellPid` (which takes the first pane with a pid > 0) because for a
# CROSS-MACHINE pane the interesting value IS zero: `Surface.shellPid` refuses to
# hand back a pid that indexes another machine's process table.
function Get-TargetPaneShellPid([string]$Target) {
    $json = & $Exe +list --json 2>$null | Out-String
    if (-not $json) { return -1 }
    try { $tree = $json | ConvertFrom-Json } catch { return -1 }
    $root = if ($tree.PSObject.Properties.Name -contains 'data') { $tree.data } else { $tree }
    foreach ($w in @($root.windows)) {
        if ($w.target -ne $Target) { continue }
        foreach ($t in @($w.tabs)) {
            $stack = New-Object System.Collections.Stack
            $stack.Push($t.splits)
            while ($stack.Count -gt 0) {
                $n = $stack.Pop()
                if ($null -eq $n) { continue }
                if ($n.type -eq 'leaf') {
                    if ($n.terminal) { return [int]$n.terminal.pid }
                } else {
                    if ($n.right) { $stack.Push($n.right) }
                    if ($n.left) { $stack.Push($n.left) }
                }
            }
        }
    }
    return -1
}

# T2470: the pane's visible text, through `+read` (piped, never redirected: a
# redirected ghoztty.exe writes nothing).
function Read-PaneText([string]$Name) {
    return (& $Exe +read --name=$Name --lines=40 2>$null | Out-String)
}

# True once the pane shows a shell prompt on its last non-blank line - cmd's
# `C:\...>` and PowerShell's `PS C:\...>` both end in `>`.
function Wait-PanePrompt([string]$Name, [int]$TimeoutMs = 20000) {
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    while ($clock.ElapsedMilliseconds -lt $TimeoutMs) {
        $lines = @((Read-PaneText $Name) -split "`r?`n" | Where-Object { $_.Trim() })
        if ($lines.Count -gt 0 -and $lines[-1].TrimEnd() -match '>$') { return $true }
        Start-Sleep -Milliseconds 400
    }
    return $false
}

function Write-PaneTail([string]$Name, [string]$Tag) {
    $lines = @((Read-PaneText $Name) -split "`r?`n" | Where-Object { $_.Trim() })
    Write-Host "       $Tag shows $($lines.Count) line(s); last 6:"
    foreach ($l in ($lines | Select-Object -Last 6)) { Write-Host "       | $l" }
}

function Launch-Gui([string[]]$ExtraArgs) {
    # persistence: caller supplies - section A runs with =false and section B with =true, and the PAIR is what this script is for.
    $app = Start-OnTestDesktop -Exe $Exe -Arguments $ExtraArgs
    Start-Sleep -Seconds 3
    if ($app.Process -and $app.Process.HasExited) { return $null }
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { return $null }
    Set-TestWindowSize -Window $top -Width 1100 -Height 700 | Out-Null
    Start-Sleep -Milliseconds 400
    $surface = Get-TestChildWindow -Window $top -Class 'GhozttyTerminal'
    if ($surface -eq [IntPtr]::Zero) { return $null }
    return @{ App = $app; Pid = $app.Pid; Top = $top; Surface = $surface }
}

# One section: launch, make the shell busy, confirm the dialog appears, let the
# shell go idle, and close again.
function Invoke-Section([string]$Label, [string[]]$ExtraArgs) {
    Write-Host ""
    Write-Host "== $Label =="

    $g = Launch-Gui $ExtraArgs
    if (-not $g) { Write-Host "SETUP FAIL: $Label GUI did not come up"; $script:fail++; return }
    Assert (-not (Test-TestDesktopLeak -ProcessId $g.Pid)) "$Label window is NOT on the interactive desktop"

    $shell = Get-PaneShellPid
    if ($shell -le 0) {
        # Not a product verdict for T41's dialog rule, but the section's whole
        # oracle rests on it - and with persistence ON it is the same code path
        # the fix uses, so say so loudly rather than skipping quietly.
        Write-Host "SETUP FAIL: $Label +list reported no shell pid for the pane"
        $script:fail++
        Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
        return
    }
    # The pid must name a LIVE process, or every descendant answer below is a
    # confident zero about nothing - which is exactly how a fix that returns a
    # meaningless pid would look green here.
    $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$shell" -ErrorAction SilentlyContinue
    Assert ($null -ne $proc) "$Label shell pid $shell names a live process"
    if ($proc) { Write-Host "       shell = $($proc.Name) ppid=$($proc.ParentProcessId)" }

    $idle0 = @(Get-DescendantPids $shell)
    Assert ($idle0.Count -eq 0) "$Label a fresh shell has no descendants (found $($idle0.Count))"

    # ---------------------------------------------------------------- busy
    Send-TestText -Window $g.Top -Target $g.Surface -Text 'ping -n 100 127.0.0.1' | Out-Null
    Send-TestKeys -Window $g.Top -Target $g.Surface -Key Enter | Out-Null
    # @(): a PS 5.1 function's array return UNROLLS, so a single descendant
    # would arrive as a bare object whose .Count is $null.
    $busy = @(Wait-Descendants $shell $true)
    Assert ($busy.Count -gt 0) "$Label ping is running under the shell ($($busy.Count) descendants)"
    if ($busy.Count -eq 0) {
        Write-Host "SETUP FAIL: $Label could not make the shell busy"
        Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
        return
    }

    # Same shell pid, read back through the OTHER consumer of it: a process
    # running inside the pane must be able to find its own pane by pid. This is
    # what `/reset-context` uses, and with session-persistence ON it answered
    # "no pane" for years - the app read a pid the agent never had (see B/agent).
    $probe = [int]$busy[0].ProcessId
    $match = (& $Exe +list --pid=$probe 2>$null | Out-String).Trim()
    Assert ($match -and $match.Length -gt 0) "$Label +list --pid finds the pane from a process inside it ('$match')"

    Send-TestKeys -Window $g.Top -Target $g.Surface -Modifiers ctrl -Key W | Out-Null
    $dlg = Wait-Dialog $g.Pid $true 5000
    Assert ($dlg -ne [IntPtr]::Zero) "$Label busy shell: ctrl+w opens the confirm dialog"
    if ($dlg -ne [IntPtr]::Zero) {
        Send-TestControlKey -Control $dlg -Key Escape | Out-Null
        $gone = Wait-Dialog $g.Pid $false
        Assert ($gone -eq [IntPtr]::Zero) "$Label Escape dismisses the busy confirm"
        Assert (Test-TestWindowVisible -Window $g.Top) "$Label window survives the cancelled close"
    }

    # ---------------------------------------------------------------- idle
    # Ctrl+C the ping and wait for the process table to agree it is gone.
    Send-TestKeys -Window $g.Top -Target $g.Surface -Modifiers ctrl -Key C | Out-Null
    $left = @(Wait-Descendants $shell $false)
    Assert ($left.Count -eq 0) "$Label ctrl+c leaves the shell with no descendants (found $($left.Count))"
    if ($left.Count -ne 0) {
        Write-Host "SETUP FAIL: $Label shell never went idle: $(($left | ForEach-Object { $_.Name }) -join ',')"
        Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
        return
    }
    Start-Sleep -Milliseconds 500

    Send-TestKeys -Window $g.Top -Target $g.Surface -Modifiers ctrl -Key W | Out-Null
    $dlg = Wait-Dialog $g.Pid $true 2500
    $closed = $false
    for ($t = 0; $t -lt 40 -and -not $closed; $t++) {
        Start-Sleep -Milliseconds 100
        $closed = (-not (Test-TestWindowExists -Window $g.Top)) -or (-not (Test-TestWindowVisible -Window $g.Top))
    }

    if ($NegativeControl) {
        Write-Host "NEGATIVE CONTROL: asserting the IDLE close still confirms - this run MUST fail"
        Assert ($dlg -ne [IntPtr]::Zero) "$Label idle shell: ctrl+w opens the confirm dialog (inverted)"
    } else {
        Assert ($dlg -eq [IntPtr]::Zero) "$Label idle shell: ctrl+w opens NO confirm dialog"
    }
    # The chord must have DONE something: no dialog plus an open window is a
    # swallowed keystroke, not a skipped confirmation.
    Assert $closed "$Label idle shell: the last pane closed without confirming"

    if ($dlg -ne [IntPtr]::Zero) { Send-TestControlKey -Control $dlg -Key Escape | Out-Null }
    Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
}

# How long to allow for the agent's pushed answer to reach the app (T356). The
# agent samples once a second and pushes only on change, so this is that tick
# plus slack for the frame. It is a WAIT, not a poll of anything the app says -
# every busy/idle verdict below is still anchored on Win32_Process.
$script:PushSettleMs = 3000

# Section C: a CROSS-MACHINE pane. A loopback `ghoztty-agent --listen` stands in
# for the other machine - the app dials it over TCP, so the connection is
# `remote` and NOT `local`, which is exactly the case where `Surface.shellPid`
# returns 0 and the local process walk has nothing to walk.
function Invoke-RemoteSection([string]$Label) {
    Write-Host ""
    Write-Host "== $Label =="

    if (-not (Test-Path $AgentExe)) {
        Write-Host "SETUP FAIL: no agent at $AgentExe"
        $script:fail++
        return
    }

    # A unique lock path so this harness agent never fights a real agent's
    # single-instance guard (the ipc-remote.ps1 precedent).
    $env:GHOSTTY_AGENT_LOCK = Join-Path $env:TEMP 'ghoztty-t356-agent.lock'
    # T1036: the agent answers for its own endpoints before it is launched.
    Assert-GhozttyIsolatedAgent -Exe $AgentExe | Out-Null
    $agent = Start-Process -FilePath $AgentExe `
        -ArgumentList "--listen", "127.0.0.1:$Port", "--headless" `
        -PassThru -WindowStyle Hidden
    Start-Sleep -Seconds 2
    if ($agent.HasExited) {
        Write-Host "SETUP FAIL: $Label listening agent exited immediately"
        $script:fail++
        return
    }

    $g = $null
    try {
        # Persistence OFF for the app's own first window, so the ONLY
        # ghoztty-agent on the box is our listener and the shell-pid oracle
        # below cannot pick up a local-agent session by mistake.
        $g = Launch-Gui @('--session-persistence=false')
        if (-not $g) { Write-Host "SETUP FAIL: $Label GUI did not come up"; $script:fail++; return }
        Assert (-not (Test-TestDesktopLeak -ProcessId $g.Pid)) "$Label window is NOT on the interactive desktop"

        $before = @(Get-TestWindows -ProcessId $g.Pid | ForEach-Object { $_.Hwnd })
        # T2470: the holders alive BEFORE the remote session exists. The shell
        # search below only accepts a holder that is NOT in this set, so a
        # holder still dying from an earlier section (slow under a parallel
        # sweep) can never be mistaken for this session's.
        $holdersBefore = @(Get-PtyHolderPids)
        & $Exe +new-remote-window --host=127.0.0.1 --port=$Port --name=t356rem 2>&1 | Out-Null
        $top = [IntPtr]::Zero
        for ($t = 0; $t -lt 60 -and $top -eq [IntPtr]::Zero; $t++) {
            Start-Sleep -Milliseconds 250
            foreach ($w in (Get-TestWindows -ProcessId $g.Pid)) {
                if ($before -notcontains $w.Hwnd) { $top = [IntPtr]$w.Hwnd; break }
            }
        }
        Assert ($top -ne [IntPtr]::Zero) "$Label +new-remote-window opened a window"
        if ($top -eq [IntPtr]::Zero) { return }
        Set-TestWindowSize -Window $top -Width 1100 -Height 700 | Out-Null
        Start-Sleep -Milliseconds 400
        $surface = Get-TestChildWindow -Window $top -Class 'GhozttyTerminal'
        if ($surface -eq [IntPtr]::Zero) {
            Write-Host "SETUP FAIL: $Label remote window has no terminal surface"
            $script:fail++
            return
        }

        # THIS is what makes the section a cross-machine one rather than an
        # accidental re-run of B: the app must report NO pid for the pane. A
        # non-zero pid here would mean the local walk could have answered, and
        # every verdict below would be about the wrong code path.
        $reported = Get-TargetPaneShellPid 't356rem'
        Assert ($reported -eq 0) "$Label the app reports no local pid for the remote pane (got $reported)"

        # The shell itself, from the OS. Since T905/T909 a session's ConPTY and
        # shell live in a per-session HOLDER process (`ghoztty-agent.exe
        # --pty-host`) that deliberately escapes the agent's job - and, on the
        # shell-parent-hop escape tier, its parent link with it. So the agent's
        # own descendants are no longer where the shell is, and this section
        # spent a while reporting "the agent spawned a shell" as a failure over
        # a session that had one (T1090). Both roots are searched, because the
        # in-process fallback (`GHOZTTY_AGENT_PTY_HOLDER=0`, or a holder that
        # would not start) still parents the shell to the agent.
        $shell = 0
        for ($t = 0; $t -lt 40 -and $shell -eq 0; $t++) {
            $fresh = @(Get-PtyHolderPids | Where-Object { $holdersBefore -notcontains $_ })
            foreach ($root in (@($agent.Id) + $fresh)) {
                foreach ($p in (Get-DescendantPids $root)) {
                    if ($p.Name -match '^(conhost|openconsole)\.exe$') { continue }
                    # A holder reached through the agent is a waypoint, not the
                    # shell; its own descendants are enumerated by this walk.
                    if ($p.Name -eq 'ghoztty-agent.exe') { continue }
                    $shell = [int]$p.ProcessId
                    break
                }
                if ($shell -ne 0) { break }
            }
            if ($shell -eq 0) { Start-Sleep -Milliseconds 250 }
        }
        Assert ($shell -gt 0) "$Label the agent spawned a shell for the remote session"
        if ($shell -le 0) { return }

        $idle0 = @(Get-DescendantPids $shell)
        Assert ($idle0.Count -eq 0) "$Label a fresh remote shell has no descendants (found $($idle0.Count))"

        # Let the agent push the IDLE answer BEFORE anything runs. This is what
        # makes the busy dialog below evidence of a real transition: without it,
        # a confirm could just as well be the app's "I was never told" default,
        # which is also a confirm.
        Start-Sleep -Milliseconds $script:PushSettleMs

        # T2470: type only into a pane that has drawn its prompt - the readiness
        # signal a person waits on. A shell process existing is not that: under
        # a parallel sweep the app's side of the remote attach can still be
        # settling, and text typed into it was the one step of this section
        # that red-flaked beside other scripts and never alone.
        $prompt = Wait-PanePrompt 't356rem'
        Assert $prompt "$Label the remote pane drew its shell prompt"
        if (-not $prompt) { Write-PaneTail 't356rem' "$Label pane"; return }

        # ---------------------------------------------------------------- busy
        Send-TestText -Window $top -Target $surface -Text 'ping -n 100 127.0.0.1' | Out-Null
        Send-TestKeys -Window $top -Target $surface -Key Enter | Out-Null
        $busy = @(Wait-Descendants $shell $true)
        Assert ($busy.Count -gt 0) "$Label ping is running under the remote shell ($($busy.Count) descendants)"
        if ($busy.Count -eq 0) {
            # Say WHICH failure this was: the text never reached the pane (no
            # `ping` on screen), or ping ran under a different shell than the
            # one this section is watching.
            Write-PaneTail 't356rem' "$Label pane"
            $everyHolder = @(Get-PtyHolderPids)
            Write-Host "       watched shell=$shell holders before=[$($holdersBefore -join ',')] now=[$($everyHolder -join ',')]"
            foreach ($root in $everyHolder) {
                foreach ($p in (Get-DescendantPids $root)) {
                    Write-Host "       holder $root -> $($p.Name) pid=$($p.ProcessId) ppid=$($p.ParentProcessId)"
                }
            }
            return
        }
        Start-Sleep -Milliseconds $script:PushSettleMs

        Send-TestKeys -Window $top -Target $surface -Modifiers ctrl -Key W | Out-Null
        $dlg = Wait-Dialog $g.Pid $true 5000
        Assert ($dlg -ne [IntPtr]::Zero) "$Label busy remote shell: ctrl+w opens the confirm dialog"
        if ($dlg -eq [IntPtr]::Zero) { Write-DialogMiss "$Label busy remote" $g.Pid $top }
        if ($dlg -ne [IntPtr]::Zero) {
            Send-TestControlKey -Control $dlg -Key Escape | Out-Null
            $gone = Wait-Dialog $g.Pid $false
            Assert ($gone -eq [IntPtr]::Zero) "$Label Escape dismisses the busy confirm"
            Assert (Test-TestWindowVisible -Window $top) "$Label remote window survives the cancelled close"
        }

        # ---------------------------------------------------------------- idle
        Send-TestKeys -Window $top -Target $surface -Modifiers ctrl -Key C | Out-Null
        $left = @(Wait-Descendants $shell $false)
        Assert ($left.Count -eq 0) "$Label ctrl+c leaves the remote shell with no descendants (found $($left.Count))"
        if ($left.Count -ne 0) { return }
        Start-Sleep -Milliseconds $script:PushSettleMs

        # T1390 SUPERSEDED THIS CASE, deliberately. Until then an idle
        # cross-machine pane closed with no dialog, exactly like an idle local
        # one - which is what T356 built and what this block used to assert.
        # Ending a process on ANOTHER machine is not the recoverable thing an
        # idle local shell is, so the gate is now widened for a remote pane and
        # the close offers Disconnect instead. The claim here is therefore the
        # opposite one, and the discriminator for it is section A: the same
        # harness, the same chord, the same idle oracle on a LOCAL pane, where
        # the close still does not confirm. Where the Disconnect offer itself is
        # exercised is test/win32/remote-disconnect.ps1.
        Send-TestKeys -Window $top -Target $surface -Modifiers ctrl -Key W | Out-Null
        $dlg = Wait-Dialog $g.Pid $true 5000

        if ($NegativeControl) {
            Write-Host "NEGATIVE CONTROL: asserting the IDLE remote close does NOT confirm - this run MUST fail"
            Assert ($dlg -eq [IntPtr]::Zero) "$Label idle remote shell: ctrl+w opens the confirm dialog (inverted)"
        } else {
            Assert ($dlg -ne [IntPtr]::Zero) "$Label idle remote shell: ctrl+w still confirms (T1390)"
        }
        if ($dlg -ne [IntPtr]::Zero) {
            $offer = @(Get-TestControls -Window $dlg -Class 'Button' |
                Where-Object { $_.Text -eq 'Disconnect' })
            Assert ($offer.Count -eq 1) "$Label idle remote shell: the confirmation offers Disconnect"
            Send-TestControlKey -Control $dlg -Key Escape | Out-Null
            $gone = Wait-Dialog $g.Pid $false
            Assert ($gone -eq [IntPtr]::Zero) "$Label idle remote shell: Escape dismisses the confirm"
            Assert (Test-TestWindowVisible -Window $top) "$Label idle remote shell: the window survives the cancelled close"
        }
    } finally {
        if ($g) { Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue }
        Stop-Process -Id $agent.Id -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 500
    }
}

# ---------------------------------------------------------------------------
# The FORCED confirmations (T357): the two branches `Surface.shellIsIdle`
# refuses to answer "idle" for, whatever the process table says.
#
# Both sections run an IDLE shell - descendant-free, asserted straight out of
# Win32_Process exactly as A-C do - because idle is the ONLY state in which the
# forced branch is the sole reason a dialog can appear. A busy shell confirms
# anyway and would prove nothing about either branch.
# ---------------------------------------------------------------------------

# Launch, then assert the pane's shell is up and sitting at its prompt with
# nothing under it. Returns the GUI handle plus the shell pid, or $null after
# reporting the setup failure itself.
function Start-IdleShellWindow([string]$Label, [string[]]$ExtraArgs) {
    $g = Launch-Gui $ExtraArgs
    if (-not $g) { Write-Host "SETUP FAIL: $Label GUI did not come up"; $script:fail++; return $null }
    Assert (-not (Test-TestDesktopLeak -ProcessId $g.Pid)) "$Label window is NOT on the interactive desktop"

    $shell = Get-PaneShellPid
    if ($shell -le 0) {
        Write-Host "SETUP FAIL: $Label +list reported no shell pid for the pane"
        $script:fail++
        Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
        return $null
    }
    $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$shell" -ErrorAction SilentlyContinue
    Assert ($null -ne $proc) "$Label shell pid $shell names a live process"

    # @(): a PS 5.1 function's array return unrolls, so one descendant would
    # arrive as a bare object whose .Count is $null.
    $idle = @(Wait-Descendants $shell $false 8000)
    Assert ($idle.Count -eq 0) "$Label the shell is idle before the close ($($idle.Count) descendants)"
    if ($idle.Count -ne 0) {
        Write-Host "SETUP FAIL: $Label shell was never idle: $(($idle | ForEach-Object { $_.Name }) -join ',')"
        Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
        return $null
    }
    Start-Sleep -Milliseconds 500
    $g.Shell = $shell
    return $g
}

# One forced-confirm check: fire $Send, expect the dialog, escape it, and
# require the window to survive. -NegativeControl inverts the verdict, so a
# negative-control run fails here too.
function Assert-ForcedConfirm([string]$Name, $Gui, [IntPtr]$Top, [scriptblock]$Send) {
    & $Send
    $dlg = Wait-Dialog $Gui.Pid $true 5000
    if ($NegativeControl) {
        Write-Host "NEGATIVE CONTROL: asserting the forced close does NOT confirm - this run MUST fail"
        Assert ($dlg -eq [IntPtr]::Zero) "$Name (inverted)"
    } else {
        Assert ($dlg -ne [IntPtr]::Zero) $Name
        if ($dlg -eq [IntPtr]::Zero) { Write-DialogMiss $Name $Gui.Pid $Top }
    }
    if ($dlg -ne [IntPtr]::Zero) {
        Send-TestControlKey -Control $dlg -Key Escape | Out-Null
        $gone = Wait-Dialog $Gui.Pid $false
        Assert ($gone -eq [IntPtr]::Zero) "$Name - Escape dismisses it"
        Assert (Test-TestWindowVisible -Window $Top) "$Name - the window survives the cancelled close"
    }
}

# Section D: `confirm-close-surface = always`.
#
# The discriminator is section A above rather than a toggle inside this
# section: nothing in a running app can turn `always` off, and A is the same
# harness, the same chord and the same idle oracle under the default config -
# where the idle close does NOT confirm. The pair is the control.
#
# Both consumers of the branch are exercised, because they are separate call
# sites: Ctrl+W is `Surface.close` -> `shellIsIdleNow`, and WM_CLOSE (the
# title-bar X / Alt+F4 path) is `Window.confirmCloseIfNeeded`, which asks
# `shellIsIdle` once per pane against one shared snapshot.
function Invoke-AlwaysSection([string]$Label) {
    Write-Host ""
    Write-Host "== $Label =="

    $g = Start-IdleShellWindow $Label @('--session-persistence=false', '--confirm-close-surface=always')
    if (-not $g) { return }
    try {
        Assert-ForcedConfirm "$Label idle shell + confirm-close-surface=always: ctrl+w still confirms" `
            $g $g.Top { Send-TestKeys -Window $g.Top -Target $g.Surface -Modifiers ctrl -Key W | Out-Null }

        Assert-ForcedConfirm "$Label idle shell + confirm-close-surface=always: the window close still confirms" `
            $g $g.Top { Send-TestWindowClose -Window $g.Top | Out-Null }
    } finally {
        Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 500
    }
}

# Section E: a READ-ONLY surface.
#
# Read-only is reachable here only through a binding action (there is no
# default chord and no CLI verb), so the window is launched with one bound -
# the same route test\win32\readonly-badge.ps1 uses.
#
# The badge (class GhozttyReadonlyBadge) is the independent oracle that the
# toggle actually landed, and doubles as this section's positive control: it
# proves chords reach this window, so "no dialog" later cannot be "no
# keystroke". And unlike `always`, read-only CAN be turned back off - so the
# section carries its own discriminator, closing the identical pane with the
# identical chord and requiring the dialog to be gone.
function Invoke-ReadonlySection([string]$Label) {
    Write-Host ""
    Write-Host "== $Label =="

    $g = Start-IdleShellWindow $Label @('--session-persistence=false', '--keybind=ctrl+shift+o=toggle_readonly')
    if (-not $g) { return }
    $closed = $false
    try {
        $badges = @(Get-TestWindows -ProcessId $g.Pid -Class 'GhozttyReadonlyBadge' | Where-Object Visible)
        Assert ($badges.Count -eq 0) "$Label no read-only badge before the toggle ($($badges.Count))"

        Send-TestKeys -Window $g.Top -Target $g.Surface -Modifiers ctrl, shift -Key O | Out-Null
        $badges = @()
        for ($t = 0; $t -lt 30 -and $badges.Count -ne 1; $t++) {
            Start-Sleep -Milliseconds 100
            $badges = @(Get-TestWindows -ProcessId $g.Pid -Class 'GhozttyReadonlyBadge' | Where-Object Visible)
        }
        Assert ($badges.Count -eq 1) "$Label the pane is read-only (badge visible: $($badges.Count))"
        if ($badges.Count -ne 1) { return }

        Assert-ForcedConfirm "$Label idle read-only shell: ctrl+w still confirms" `
            $g $g.Top { Send-TestKeys -Window $g.Top -Target $g.Surface -Modifiers ctrl -Key W | Out-Null }

        # ------------------------------------------------- the discriminator
        # Same pane, same chord, read-only turned back OFF: the dialog must be
        # gone. Without this, a section that confirmed for some unrelated
        # reason would read as green.
        Send-TestKeys -Window $g.Top -Target $g.Surface -Modifiers ctrl, shift -Key O | Out-Null
        $badges = @(Get-TestWindows -ProcessId $g.Pid -Class 'GhozttyReadonlyBadge' | Where-Object Visible)
        for ($t = 0; $t -lt 30 -and $badges.Count -ne 0; $t++) {
            Start-Sleep -Milliseconds 100
            $badges = @(Get-TestWindows -ProcessId $g.Pid -Class 'GhozttyReadonlyBadge' | Where-Object Visible)
        }
        Assert ($badges.Count -eq 0) "$Label read-only turned back off (badge gone: $($badges.Count))"

        $left = @(Get-DescendantPids $g.Shell)
        Assert ($left.Count -eq 0) "$Label the shell is still idle for the control close ($($left.Count))"

        Send-TestKeys -Window $g.Top -Target $g.Surface -Modifiers ctrl -Key W | Out-Null
        $dlg = Wait-Dialog $g.Pid $true 2500
        for ($t = 0; $t -lt 40 -and -not $closed; $t++) {
            Start-Sleep -Milliseconds 100
            $closed = (-not (Test-TestWindowExists -Window $g.Top)) -or (-not (Test-TestWindowVisible -Window $g.Top))
        }
        Assert ($dlg -eq [IntPtr]::Zero) "$Label no longer read-only: the idle close confirms nothing"
        # No dialog plus an open window would be a swallowed chord, not a
        # skipped confirmation.
        Assert $closed "$Label no longer read-only: the pane closed without confirming"
        if ($dlg -ne [IntPtr]::Zero) { Send-TestControlKey -Control $dlg -Key Escape | Out-Null }
    } finally {
        Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 500
    }
}

# Section F: a FRESH default shell (T3133, the Mac's 8c6987575 rule).
#
# A pane running its own default shell that the user has sent nothing to is
# running nothing they started, so closing it does not ask - even when the
# process table says "busy", which is what a shell whose startup (a profile
# helper, an AutoRun) still has a child running looks like. Before T3133 the
# Windows close decided on the process table alone and asked.
#
# The busy-but-fresh state is staged WITHOUT sending the pane any input: a
# `ping` is started with the pane's shell as its PARENT
# (PROC_THREAD_ATTRIBUTE_PARENT_PROCESS), so Win32_Process - and the app's own
# ProcessTree - reads the shell as having a descendant. No registry AutoRun or
# shell profile is touched; those are user state.
#
#   untouched  fresh + busy, nothing typed -> ctrl+w closes with NO dialog.
#              The discriminator: without the rule this exact state confirms.
#   typed      fresh + busy, ONE character typed (no Enter) -> the dialog is
#              back. Proves a keystroke through the Win32-input-mode path (which
#              bypasses the core's keyCallback) counts as input, and is the
#              positive control that the chord reaches this window.
#   send-keys  fresh + busy, `+send-keys` one character -> the dialog is back.
#
# -NegativeControl inverts the `untouched` verdict.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class T3133ParentSpawn {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct STARTUPINFO {
        public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
        public int dwX; public int dwY; public int dwXSize; public int dwYSize;
        public int dwXCountChars; public int dwYCountChars; public int dwFillAttribute;
        public int dwFlags; public short wShowWindow; public short cbReserved2;
        public IntPtr lpReserved2; public IntPtr hStdInput; public IntPtr hStdOutput; public IntPtr hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct STARTUPINFOEX { public STARTUPINFO StartupInfo; public IntPtr lpAttributeList; }
    [StructLayout(LayoutKind.Sequential)]
    struct PROCESS_INFORMATION { public IntPtr hProcess; public IntPtr hThread; public int dwProcessId; public int dwThreadId; }
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool UpdateProcThreadAttribute(IntPtr list, uint flags, IntPtr attr, IntPtr value, IntPtr size, IntPtr prev, IntPtr retSize);
    [DllImport("kernel32.dll")]
    static extern void DeleteProcThreadAttributeList(IntPtr list);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CreateProcessW(string app, StringBuilder cmd, IntPtr pa, IntPtr ta, bool inherit,
        uint flags, IntPtr env, string cwd, ref STARTUPINFOEX si, out PROCESS_INFORMATION pi);

    // Start `cmdLine` with `parentPid` as its parent; returns the new pid, or
    // a negative Win32 error code.
    public static int Spawn(int parentPid, string cmdLine) {
        IntPtr parent = OpenProcess(0x0080 /* PROCESS_CREATE_PROCESS */, false, parentPid);
        if (parent == IntPtr.Zero) return -Marshal.GetLastWin32Error();
        IntPtr size = IntPtr.Zero;
        InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
        IntPtr list = Marshal.AllocHGlobal(size);
        IntPtr val = Marshal.AllocHGlobal(IntPtr.Size);
        try {
            if (!InitializeProcThreadAttributeList(list, 1, 0, ref size)) return -Marshal.GetLastWin32Error();
            Marshal.WriteIntPtr(val, parent);
            if (!UpdateProcThreadAttribute(list, 0, (IntPtr)0x00020000 /* PARENT_PROCESS */, val,
                    (IntPtr)IntPtr.Size, IntPtr.Zero, IntPtr.Zero)) return -Marshal.GetLastWin32Error();
            STARTUPINFOEX si = new STARTUPINFOEX();
            si.StartupInfo.cb = Marshal.SizeOf(typeof(STARTUPINFOEX));
            si.lpAttributeList = list;
            PROCESS_INFORMATION pi;
            // EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW
            if (!CreateProcessW(null, new StringBuilder(cmdLine), IntPtr.Zero, IntPtr.Zero, false,
                    0x00080000 | 0x08000000, IntPtr.Zero, null, ref si, out pi)) return -Marshal.GetLastWin32Error();
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
            DeleteProcThreadAttributeList(list);
            return pi.dwProcessId;
        } finally {
            Marshal.FreeHGlobal(val);
            Marshal.FreeHGlobal(list);
            CloseHandle(parent);
        }
    }
}
'@

# The first pane's id from `+list --json`, for `+send-keys --target=`.
function Get-PaneId {
    $json = & $Exe +list --json 2>$null | Out-String
    if (-not $json) { return '' }
    try { $tree = $json | ConvertFrom-Json } catch { return '' }
    $root = if ($tree.PSObject.Properties.Name -contains 'data') { $tree.data } else { $tree }
    foreach ($w in @($root.windows)) {
        foreach ($t in @($w.tabs)) {
            $stack = New-Object System.Collections.Stack
            $stack.Push($t.splits)
            while ($stack.Count -gt 0) {
                $n = $stack.Pop()
                if ($null -eq $n) { continue }
                if ($n.type -eq 'leaf') {
                    if ($n.terminal -and $n.terminal.id) { return [string]$n.terminal.id }
                } else {
                    if ($n.right) { $stack.Push($n.right) }
                    if ($n.left) { $stack.Push($n.left) }
                }
            }
        }
    }
    return ''
}

# Launch a window and make its fresh shell look busy without typing into it.
# Returns the GUI record with .Shell and .Foreign set, or $null (SETUP FAIL).
function Start-FreshBusyWindow([string]$Label, [string[]]$ExtraArgs) {
    $g = Launch-Gui $ExtraArgs
    if (-not $g) { Write-Host "SETUP FAIL: $Label GUI did not come up"; $script:fail++; return $null }
    Assert (-not (Test-TestDesktopLeak -ProcessId $g.Pid)) "$Label window is NOT on the interactive desktop"
    $shell = 0
    for ($t = 0; $t -lt 20 -and $shell -le 0; $t++) {
        $shell = Get-PaneShellPid
        if ($shell -le 0) { Start-Sleep -Milliseconds 300 }
    }
    if ($shell -le 0) {
        Write-Host "SETUP FAIL: $Label +list reported no shell pid for the pane"
        $script:fail++
        Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
        return $null
    }
    $foreign = [T3133ParentSpawn]::Spawn($shell, "$env:SystemRoot\System32\PING.EXE -n 120 127.0.0.1")
    if ($foreign -le 0) {
        Write-Host "SETUP FAIL: $Label could not start a child under shell $shell (error $(-$foreign))"
        $script:fail++
        Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
        return $null
    }
    $g.Shell = $shell
    $g.Foreign = $foreign
    # The independent oracle that the shell now reads BUSY: its descendants,
    # straight from Win32_Process. Without this the `untouched` verdict could
    # be an idle shell closing silently under the older T41 rule.
    $busy = @(Wait-Descendants $shell $true 8000)
    $named = @($busy | Where-Object { [int]$_.ProcessId -eq $foreign })
    Assert ($named.Count -eq 1) "$Label the staged child $foreign is a descendant of the fresh shell $shell ($($busy.Count) descendants)"
    Start-Sleep -Milliseconds 500
    return $g
}

function Stop-FreshBusyWindow($g) {
    if (-not $g) { return }
    if ($g.Foreign -gt 0) { Stop-Process -Id $g.Foreign -Force -ErrorAction SilentlyContinue }
    Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
}

# Fire ctrl+w and report @{ Dialog; Closed }. Escapes any dialog it opened.
function Invoke-CloseChord($g) {
    Send-TestKeys -Window $g.Top -Target $g.Surface -Modifiers ctrl -Key W | Out-Null
    $dlg = Wait-Dialog $g.Pid $true 3000
    $closed = $false
    if ($dlg -eq [IntPtr]::Zero) {
        for ($t = 0; $t -lt 40 -and -not $closed; $t++) {
            Start-Sleep -Milliseconds 100
            $closed = (-not (Test-TestWindowExists -Window $g.Top)) -or (-not (Test-TestWindowVisible -Window $g.Top))
        }
    } else {
        Send-TestControlKey -Control $dlg -Key Escape | Out-Null
        [void](Wait-Dialog $g.Pid $false)
    }
    return @{ Dialog = ($dlg -ne [IntPtr]::Zero); Closed = $closed }
}

function Invoke-FreshSection([string]$Label, [string[]]$ExtraArgs, [switch]$SendKeys) {
    Write-Host ""
    Write-Host "== $Label =="

    # untouched: the discriminator.
    $g = Start-FreshBusyWindow "$Label/untouched" $ExtraArgs
    if ($g) {
        try {
            $r = Invoke-CloseChord $g
            if ($NegativeControl) {
                Write-Host "NEGATIVE CONTROL: asserting the untouched fresh close DOES confirm - this run MUST fail"
                Assert $r.Dialog "$Label/untouched fresh busy shell: ctrl+w opens the confirm dialog (inverted)"
            } else {
                Assert (-not $r.Dialog) "$Label/untouched fresh busy shell: ctrl+w opens NO confirm dialog"
            }
            # No dialog plus an open window is a swallowed chord, not a skip.
            Assert ($r.Dialog -or $r.Closed) "$Label/untouched the chord acted: the pane closed or asked"
        } finally { Stop-FreshBusyWindow $g }
    }

    # typed: one character, no Enter.
    $g = Start-FreshBusyWindow "$Label/typed" $ExtraArgs
    if ($g) {
        try {
            Send-TestText -Window $g.Top -Target $g.Surface -Text 'x' | Out-Null
            Start-Sleep -Milliseconds 600
            $r = Invoke-CloseChord $g
            Assert $r.Dialog "$Label/typed one typed character: ctrl+w opens the confirm dialog"
            Assert (-not $r.Closed) "$Label/typed the window survives the cancelled close"
        } finally { Stop-FreshBusyWindow $g }
    }

    if (-not $SendKeys) { return }
    # send-keys: the CLI's input path.
    $g = Start-FreshBusyWindow "$Label/send-keys" $ExtraArgs
    if ($g) {
        try {
            $pane = Get-PaneId
            Assert ($pane -ne '') "$Label/send-keys +list names the pane ('$pane')"
            $out = (& $Exe +send-keys "--target=$pane" 'x' 2>$null | Out-String).Trim()
            Write-Host "       +send-keys -> $out"
            Start-Sleep -Milliseconds 600
            $r = Invoke-CloseChord $g
            Assert $r.Dialog "$Label/send-keys one character over +send-keys: ctrl+w opens the confirm dialog"
        } finally { Stop-FreshBusyWindow $g }
    }
}

# Section J: a RE-ATTACHED agent session (T3156).
#
# A pane that re-attaches a session the agent kept alive across an app restart
# is not a fresh shell - it can be mid-work - so `Surface.fresh_default_shell`
# is false for it (`freshDefaultShell` reads `session_attached`) and the close
# falls back to the process-table rule. Section G is the discriminator: the
# IDENTICAL untouched busy state on a fresh agent pane closes with no dialog.
#
#   busy  re-attached + busy, nothing typed -> ctrl+w confirms.
#   idle  the same pane once its staged child is gone -> ctrl+w closes with no
#         dialog. Proves J's dialog came from the busy process table and not
#         from re-attachment forcing one, and that the chord reaches the pane.
#
# Oracles are independent of the app's verdict: the agent outliving the app
# kill (process table), the shell pid being the SAME process before and after
# the restart (so the pane re-attached rather than relaunched), and the staged
# child read out of Win32_Process.
function Invoke-ReattachSection([string]$Label) {
    Write-Host ""
    Write-Host "== $Label =="
    $layoutPath = Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA

    $g0 = Launch-Gui @('--session-persistence=true')
    if (-not $g0) { Write-Host "SETUP FAIL: $Label first GUI did not come up"; $script:fail++; return }
    $shell0 = 0
    for ($t = 0; $t -lt 20 -and $shell0 -le 0; $t++) {
        $shell0 = Get-PaneShellPid
        if ($shell0 -le 0) { Start-Sleep -Milliseconds 300 }
    }
    if ($shell0 -le 0) {
        Write-Host "SETUP FAIL: $Label +list reported no shell pid before the restart"
        $script:fail++
        return
    }
    # The restart restores from the layout manifest (a 250ms debounced write);
    # wait for it to land so the relaunch has something to re-attach.
    $saved = $false
    for ($t = 0; $t -lt 40 -and -not $saved; $t++) {
        Start-Sleep -Milliseconds 250
        $saved = (Test-Path $layoutPath) -and ((Get-Item $layoutPath).Length -gt 0)
    }
    Assert $saved "$Label the session layout was written before the restart"

    # Kill the app only: the agent keeps the session (and its shell) alive.
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 1500)
    $agents = @(Get-CimInstance Win32_Process -Filter "Name='ghoztty-agent.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith((Join-Path $repo 'zig-out'), 'OrdinalIgnoreCase') })
    Assert ($agents.Count -ge 1) "$Label the agent survived the app kill ($($agents.Count))"
    Assert ($null -ne (Get-Process -Id $shell0 -ErrorAction SilentlyContinue)) "$Label the shell $shell0 survived the app kill"

    $g = Launch-Gui @('--session-persistence=true')
    if (-not $g) { Write-Host "SETUP FAIL: $Label relaunched GUI did not come up"; $script:fail++; return }
    $g.Foreign = 0
    try {
        Assert (-not (Test-TestDesktopLeak -ProcessId $g.Pid)) "$Label window is NOT on the interactive desktop"
        $shell = 0
        for ($t = 0; $t -lt 30 -and $shell -ne $shell0; $t++) {
            $shell = Get-PaneShellPid
            if ($shell -ne $shell0) { Start-Sleep -Milliseconds 300 }
        }
        Assert ($shell -eq $shell0) "$Label the pane RE-ATTACHED the same shell (before $shell0, after $shell)"
        if ($shell -ne $shell0) { return }

        $foreign = [T3133ParentSpawn]::Spawn($shell, "$env:SystemRoot\System32\PING.EXE -n 120 127.0.0.1")
        if ($foreign -le 0) {
            Write-Host "SETUP FAIL: $Label could not start a child under shell $shell (error $(-$foreign))"
            $script:fail++
            return
        }
        $g.Foreign = $foreign
        $busy = @(Wait-Descendants $shell $true 8000)
        $named = @($busy | Where-Object { [int]$_.ProcessId -eq $foreign })
        Assert ($named.Count -eq 1) "$Label the staged child $foreign is a descendant of the re-attached shell ($($busy.Count) descendants)"

        # busy: nothing typed, and still it must ask. No settle needed: the
        # close takes its own process-table snapshot (`closeNeedsConfirmNow`),
        # and Wait-Descendants above already saw the same table read busy.
        $r = Invoke-CloseChord $g
        if ($NegativeControl) {
            Write-Host "NEGATIVE CONTROL: asserting the re-attached busy close does NOT confirm - this run MUST fail"
            Assert (-not $r.Dialog) "$Label/busy re-attached untouched busy shell: ctrl+w opens NO dialog (inverted)"
        } else {
            Assert $r.Dialog "$Label/busy re-attached untouched busy shell: ctrl+w opens the confirm dialog"
            if (-not $r.Dialog) { Write-DialogMiss "$Label/busy" $g.Pid $g.Top }
        }
        Assert (-not $r.Closed) "$Label/busy the window survives the cancelled close"

        # idle: the same pane with the child gone closes silently.
        Stop-Process -Id $foreign -Force -ErrorAction SilentlyContinue
        $left = @(Wait-Descendants $shell $false 8000)
        Assert ($left.Count -eq 0) "$Label/idle the shell has no descendants once the child is stopped ($($left.Count))"
        $r = Invoke-CloseChord $g
        Assert (-not $r.Dialog) "$Label/idle re-attached idle shell: ctrl+w opens NO confirm dialog"
        Assert ($r.Dialog -or $r.Closed) "$Label/idle the chord acted: the pane closed or asked"
    } finally { Stop-FreshBusyWindow $g }
}

Stop-RepoProcesses @('ghoztty', 'ghoztty-agent')
Reset-AgentState
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    Invoke-Section 'A/exec' @('--session-persistence=false')
    Stop-RepoProcesses @('ghoztty')
    Reset-AgentState
    Invoke-Section 'B/agent' @('--session-persistence=true')
    Stop-RepoProcesses @('ghoztty', 'ghoztty-agent')
    Reset-AgentState
    Invoke-RemoteSection 'C/remote'
    Stop-RepoProcesses @('ghoztty', 'ghoztty-agent')
    Reset-AgentState
    Invoke-AlwaysSection 'D/always'
    Stop-RepoProcesses @('ghoztty')
    Reset-AgentState
    Invoke-ReadonlySection 'E/readonly'
    Stop-RepoProcesses @('ghoztty')
    Reset-AgentState
    Invoke-FreshSection 'F/fresh-exec' @('--session-persistence=false') -SendKeys
    Stop-RepoProcesses @('ghoztty')
    Reset-AgentState
    Invoke-FreshSection 'G/fresh-agent' @('--session-persistence=true')
    Stop-RepoProcesses @('ghoztty', 'ghoztty-agent')
    Reset-AgentState
    # T3155: a shell the user PICKED (Settings writes `command = cmd.exe`) is
    # still their default shell, so it is fresh too. Before the fix the
    # explicit `command` cleared freshness and H/I untouched confirmed.
    Invoke-FreshSection 'H/fresh-exec-picked' @('--session-persistence=false', '--command=cmd.exe')
    Stop-RepoProcesses @('ghoztty')
    Reset-AgentState
    Invoke-FreshSection 'I/fresh-agent-picked' @('--session-persistence=true', '--command=cmd.exe')
    Stop-RepoProcesses @('ghoztty', 'ghoztty-agent')
    Reset-AgentState
    Invoke-ReattachSection 'J/reattached-agent'

    Complete-TestBody  # T1039: the last statement of the body an unwind can skip
} finally {
    Stop-RepoProcesses @('ghoztty', 'ghoztty-agent')
    $fgSeen = @(Stop-TestForegroundWatch)
    $leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground'
    Remove-TestDesktop $td
}

# A green run stamps the covered files (T783) so guard-due can answer "has this
# harness been run against the code as it now stands?". Red leaves the stamp
# alone - red stays due - and so does a -NegativeControl run, whose whole point
# is to score red.
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard close-confirm -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ""
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Unit 'checks'
