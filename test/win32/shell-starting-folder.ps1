# A starting folder per shell (T3770): `shell-working-directory = <shell>=<folder>`.
#
# Before this, every Windows shell started in the one global
# `working-directory` and every WSL shell in `~`, with no way to give one shell
# its own folder. The key names a folder per shell; a pane opened on that shell
# with no folder of its own (nothing explicit, nothing inherited from a pane of
# the same family) starts there. A WSL shell's folder rides `wsl.exe --cd`, a
# Windows shell's is its process cwd. Settings > Terminal > Shell lists the
# values and checks each as it is typed.
#
# WSL is never started (CLAUDE.md): the "WSL" shell is a copy of cmd.exe named
# wsl.exe - the family and the matching are read off the program's NAME - and
# the folder it was handed is read off its command line (`--cd <folder>`). The
# "Windows" shell is the same bytes named notwsl.exe. No folder here holds
# `/c`, `/k` or `/r`: cmd finds those switches INSIDE a token (T3754's trap).
#
# Sections (both run once with session persistence OFF - plain ConPTY panes -
# and again with it ON - agent panes, the other spawn path):
#   A  the startup window, on the Windows stub as the default shell, starts in
#      that shell's own folder and NOT in the global `working-directory`.
#      Before T3770 it read the global folder.
#   B  a WSL split of a Windows pane (nothing to inherit across families)
#      starts at the WSL shell's folder: `--cd /home/n3770/wip`, where it used
#      to be `--cd ~`.
#   C  what must not move: an explicit `--working-directory` wins for both
#      families (a Linux one for WSL, an explicit `~` included), and a split
#      of a Windows pane still inherits that pane's folder.
#   D  (persistence OFF only) Settings: typing a value that cannot work shows
#      the row's problem before Enter, Enter refuses it with the file
#      untouched, and a good value is written.
#   E  (persistence OFF only, T3907) with the WSL stub as the shell for new
#      windows, a bare folder (`~/git`, no `shell=`) is saved for that shell
#      and a new WSL window starts there; a refused value survives a page
#      switch, Tab and closing Settings (only Esc gives it up); reopened, the
#      row still shows the saved folder.
#   F  (T3906, persistence OFF and ON) the bare WSL stub as the DEFAULT shell,
#      a Windows `working-directory` and no per-shell folder: the startup
#      window and a plain +new-window are both handed `--cd ~`. Before T3906
#      they got no folder at all, so a real distro opened in the /mnt/c
#      mirror of the Windows folder.
#   G  (persistence OFF only, T3905) a WSL folder on a Windows drive
#      (`/mnt/q/git`, `/mnt/c`) shows an amber note as it is typed and once
#      saved, a Linux-home one clears it, the hint steers to ~/..., the warned
#      folder still saves and a new WSL window starts there, and no real
#      wsl.exe was started by any of it.
#   H  (persistence OFF only, T3909) with the WSL stub as the shell, 'Start
#      new windows in' talks Linux: it shows that shell's own folder, its menu
#      offers Linux home (~) and a typed Linux folder and nothing Windows, a
#      typed Windows folder is refused, ~/src2 is written as the shell's one
#      wsl= entry (working-directory untouched) and a new window starts there,
#      Linux home drops the entry, and a Windows shell gets the Windows row back.
#   I  (persistence OFF only, T3910) 'Starting folder per shell' is a shell |
#      folder table: the file's entries read back as shell + folder pairs,
#      Add a Shell... > WSL: Ubuntu + ~/src writes wsl:Ubuntu=~/src, a folder
#      that does not fit the row's shell is refused with the file untouched,
#      a folder edit and a shell pick rewrite their row in place, remove
#      drops it, and the painted folder cell is a real hit. D/E/G above drive
#      the same key through its raw typed path, which the rules still check.
#
# -NegativeControl starts the app WITHOUT the per-shell lines and keeps A's
# assertion, so A must go red: the proof that A can tell the two apart.
#
#   powershell -NoProfile -File test\win32\shell-starting-folder.ps1
#
# Runs on a background Win32 desktop (test/win32/lib/TestDesktop.ps1) and
# asserts at the end that it never took the user's foreground. Only touches
# ghoztty processes running from this repo's zig-out.
param([string]$ExePath, [switch]$NegativeControl)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')

$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }

$env:GHOZTTY_PIPE_SUFFIX = "-t3770$PID"

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')   # Invoke-GhozttyIpc
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$errlog = Join-Path $env:TEMP "ghoztty-t3770-stderr-$PID.log"
$tmp = Join-Path $env:TEMP "ghoztty-t3770-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
$global = Join-Path $tmp 'global'
$start = Join-Path $tmp 'start'
$near = Join-Path $tmp 'near'
$elsewhere = Join-Path $tmp 'elsewhere'
foreach ($d in @($global, $start, $near, $elsewhere)) { New-Item -ItemType Directory -Force $d | Out-Null }

$stubDir = Join-Path $tmp 'stub'
New-Item -ItemType Directory -Force $stubDir | Out-Null
$stubWsl = Join-Path $stubDir 'wsl.exe'
$stubWin = Join-Path $stubDir 'notwsl.exe'
Copy-Item (Join-Path $env:SystemRoot 'System32\cmd.exe') $stubWsl -Force
Copy-Item (Join-Path $env:SystemRoot 'System32\cmd.exe') $stubWin -Force

$wslFolder = '/home/n3770/wip'

# This dev build's own config, in a temp XDG home: the stub as the default
# shell, a global folder, and (unless the negative control) one folder per shell.
$cfgHome = Join-Path $tmp 'xdg'
$cfgDir = Join-Path $cfgHome 'ghostty'
$cfgFile = Join-Path $cfgDir 'config-debug.ghostty'
New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null
function Write-Config([bool]$wslDefault = $false) {
    if ($wslDefault) {
        # F (T3906): the bare WSL stub as the default shell, a Windows global
        # folder, and NO per-shell folder - the shape that used to open in the
        # /mnt/c mirror of that Windows folder.
        $lines = @("command = $stubWsl", "working-directory = $global")
        [System.IO.File]::WriteAllText($cfgFile, (($lines -join "`n") + "`n"))
        return
    }
    $lines = @(
        "command = $stubWin",
        "working-directory = $global"
    )
    if (-not $NegativeControl) {
        $lines += "shell-working-directory = wsl=$wslFolder"
        $lines += "shell-working-directory = notwsl.exe=$start"
    }
    [System.IO.File]::WriteAllText($cfgFile, (($lines -join "`n") + "`n"))
}
function Read-Config {
    if (-not (Test-Path $cfgFile)) { return '' }
    return [System.IO.File]::ReadAllText($cfgFile)
}

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Reset-RepoState {
    [void](Reset-GhozttyTestState -Exe $exe -SettleMs 900)
}

function Run-CliArgs($argv, [int]$timeoutSec = 20) {
    $r = Invoke-OnTestDesktop -Exe $exe -Arguments $argv -TimeoutSec $timeoutSec
    return [pscustomobject]@{
        Code = $(if ($r.TimedOut) { $null } else { $r.ExitCode })
        Text = $(if ($null -ne $r.Output) { $r.Output } else { '' })
    }
}

function Test-SameDir([string]$a, [string]$b) {
    if (-not $a -or -not $b) { return $false }
    return ($a.Replace('/', '\').TrimEnd('\')) -ieq ($b.Replace('/', '\').TrimEnd('\'))
}

function Leaves-Of($node) {
    if ($null -eq $node) { return @() }
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    if ($node.type -eq 'split') { return @(Leaves-Of $node.left) + @(Leaves-Of $node.right) }
    return @()
}

function Get-Windows {
    $list = Run-CliArgs @('+list', '--json')
    if ($list.Code -ne 0) { return @() }
    $tree = $null
    try { $tree = $list.Text | ConvertFrom-Json } catch { return @() }
    return @(if ($null -ne $tree.data) { $tree.data.windows } else { $tree.windows })
}

function Get-LeavesOf($w) {
    $out = @()
    foreach ($tab in @($w.tabs)) { $out += @(Leaves-Of $tab.splits) }
    return @($out)
}

function Get-WindowLeaves([string]$target) {
    $w = @(Get-Windows | Where-Object { $_.target -eq $target })
    if ($w.Count -lt 1) { return @() }
    return @(Get-LeavesOf $w[0])
}

# Every leaf of every window, for the startup window (it has no target).
function Get-AllLeaves {
    $out = @()
    foreach ($w in @(Get-Windows)) { $out += @(Get-LeavesOf $w) }
    return @($out)
}

function Wait-AnyLeafCwd([string]$want, [int]$TimeoutMs = 15000) {
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    $seen = ''
    while ((Get-Date) -lt $deadline) {
        $all = @(Get-AllLeaves)
        foreach ($leaf in $all) { if (Test-SameDir $leaf.working_directory $want) { return $leaf.working_directory } }
        if ($all.Count -gt 0) { $seen = (@($all | ForEach-Object { $_.working_directory }) -join ' | ') }
        Start-Sleep -Milliseconds 250
    }
    return $seen
}

function Wait-PaneCount([string]$target, [int]$want, [int]$TimeoutMs = 15000) {
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    $leaves = @()
    while ((Get-Date) -lt $deadline) {
        $leaves = @(Get-WindowLeaves $target)
        if ($leaves.Count -ge $want) { return $leaves }
        Start-Sleep -Milliseconds 250
    }
    return $leaves
}

function Wait-LeafCwd([string]$target, [string]$paneId, [string]$want, [int]$TimeoutMs = 15000) {
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    $cwd = ''
    while ((Get-Date) -lt $deadline) {
        foreach ($leaf in @(Get-WindowLeaves $target)) {
            if ($leaf.id -eq $paneId) { $cwd = $leaf.working_directory }
        }
        if (Test-SameDir $cwd $want) { return $cwd }
        Start-Sleep -Milliseconds 250
    }
    return $cwd
}

function New-LeafOf([string]$target, $known) {
    foreach ($leaf in @(Get-WindowLeaves $target)) {
        if ($known -notcontains $leaf.id) { return $leaf }
    }
    return $null
}

# The command lines of the processes the app started from one stub.
function Get-StubCommandLines([string]$stub) {
    return @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and ($_.ExecutablePath -ieq $stub) } |
        ForEach-Object { $_.CommandLine })
}
function Wait-StubCommandLine([string]$stub, [string]$pattern, [int]$TimeoutMs = 15000) {
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    while ((Get-Date) -lt $deadline) {
        $hit = @(Get-StubCommandLines $stub | Where-Object { $_ -like $pattern })
        if ($hit.Count -gt 0) { return $hit[0] }
        Start-Sleep -Milliseconds 250
    }
    return $null
}

function Start-App([bool]$persistence, [bool]$wslDefault = $false) {
    Write-Config $wslDefault
    Remove-Item $errlog -ErrorAction SilentlyContinue
    $env:XDG_CONFIG_HOME = $cfgHome
    $env:GHOZTTY_SETTINGS_BACKUP_DIR = (Join-Path $tmp 'backups')
    try {
        $a = @()
        if (-not $persistence) { $a += '--session-persistence=false' }
        $script:app = Start-OnTestDesktop -Exe $exe -Arguments $a -StdErr $errlog
    } finally {
        Remove-Item Env:XDG_CONFIG_HOME -ErrorAction SilentlyContinue
        Remove-Item Env:GHOZTTY_SETTINGS_BACKUP_DIR -ErrorAction SilentlyContinue
    }
    if (-not $script:app -or ($script:app.Process -and $script:app.Process.HasExited)) { return $false }
    $top = Wait-TestWindow -ProcessId $script:app.Pid -Class 'GhozttyWindow'
    return ($top -ne [IntPtr]::Zero)
}

function Run-Sections([string]$tag, [bool]$persistence) {
    # --- A: the startup window starts in its shell's own folder -----------
    $got = Wait-AnyLeafCwd $start
    Assert (Test-SameDir $got $start) "A[$tag]: the startup window, on the Windows stub, starts in that shell's folder (got '$got')"
    Assert (-not (Test-SameDir $got $global)) "A[$tag]: and not in the global working-directory"
    if ($NegativeControl) { return }

    # A window on the Windows stub, explicitly in `near` (the fixture for B/C).
    $winTarget = "t3770win$tag$PID"
    $r = Run-CliArgs @('+new-window', "--target=$winTarget", "--shell=$stubWin", "--working-directory=$near")
    Assert ($r.Code -eq 0) "C[$tag]: +new-window --shell=<windows stub> --working-directory=near exits 0 (got '$($r.Code)' $($r.Text))"
    $leaves = @(Wait-PaneCount $winTarget 1)
    if ($leaves.Count -lt 1) { Assert $false "C[$tag]: the Windows-stub window has a pane"; return }
    $winPane = $leaves[0].id
    $cwd = Wait-LeafCwd $winTarget $winPane $near
    Assert (Test-SameDir $cwd $near) "C[$tag]: an explicit --working-directory beats the shell's own folder (got '$cwd')"

    # C: a split of that Windows pane still inherits its folder.
    $known = @(@(Get-WindowLeaves $winTarget) | ForEach-Object { $_.id })
    $r = Run-CliArgs @('+split', "--pane=$winPane", "--shell=$stubWin")
    [void](Wait-PaneCount $winTarget 2)
    $s = New-LeafOf $winTarget $known
    $sCwd = ''
    if ($null -ne $s) { $sCwd = Wait-LeafCwd $winTarget $s.id $near }
    Assert (Test-SameDir $sCwd $near) "C[$tag]: a Windows split of a Windows pane still inherits its folder, not the shell's own (got '$sCwd')"

    # --- B: a WSL split of the Windows pane: nothing crosses families ------
    $r = Run-CliArgs @('+split', "--pane=$winPane", "--shell=$stubWsl")
    Assert ($r.Code -eq 0) "B[$tag]: +split --shell=<wsl stub> of a Windows pane exits 0 (got '$($r.Code)')"
    $hit = Wait-StubCommandLine $stubWsl "*--cd $wslFolder*"
    $seen = (@(Get-StubCommandLines $stubWsl) | ForEach-Object { ($_ -split 'stub\\')[-1] }) -join ' | '
    Assert ($null -ne $hit) "B[$tag]: the WSL split started at the WSL shell's own folder, --cd $wslFolder (stub processes: $seen)"

    # --- C: an explicit folder wins for WSL too, `~` included --------------
    $r = Run-CliArgs @('+new-window', "--target=t3770ask$tag$PID", "--shell=$stubWsl", '--working-directory=/home/n3770/asked')
    Assert ($r.Code -eq 0) "C[$tag]: +new-window --shell=<wsl stub> --working-directory=/home/... exits 0 (got '$($r.Code)' $($r.Text))"
    $hit = Wait-StubCommandLine $stubWsl '*--cd /home/n3770/asked*'
    Assert ($null -ne $hit) "C[$tag]: an explicit Linux folder beats the WSL shell's own (got '$hit')"
    $before = @(Get-StubCommandLines $stubWsl | Where-Object { $_ -like '*--cd ~*' }).Count
    $r = Run-CliArgs @('+new-window', "--target=t3770home$tag$PID", "--shell=$stubWsl", '--working-directory=~')
    Assert ($r.Code -eq 0) "C[$tag]: +new-window --shell=<wsl stub> --working-directory=~ exits 0 (got '$($r.Code)' $($r.Text))"
    $deadline = (Get-Date).AddSeconds(15)
    $after = $before
    while ((Get-Date) -lt $deadline -and $after -le $before) {
        Start-Sleep -Milliseconds 250
        $after = @(Get-StubCommandLines $stubWsl | Where-Object { $_ -like '*--cd ~*' }).Count
    }
    $seen = (@(Get-StubCommandLines $stubWsl) | ForEach-Object { ($_ -split 'stub\\')[-1] }) -join ' | '
    Assert ($after -gt $before) "C[$tag]: an explicit ~ is kept, not replaced by the shell's own folder (stub processes: $seen)"
}

# --- F (T3906): a default WSL shell never starts in a Windows folder -------
# The default shell is the bare WSL stub, with no folder in its command line
# and a Windows `working-directory`. Every new pane on it - the startup window
# and a plain +new-window - must be handed `--cd ~`, so the distro opens in its
# own home instead of translating the Windows folder into /mnt/c/....
function Run-WslDefault([string]$tag) {
    $hit = Wait-StubCommandLine $stubWsl '*--cd ~*'
    $seen = (@(Get-StubCommandLines $stubWsl) | ForEach-Object { ($_ -split 'stub\\')[-1] }) -join ' | '
    Assert ($null -ne $hit) "F[$tag]: the startup window on a default WSL shell is handed --cd ~, not its Windows folder (stub processes: $seen)"
    $before = @(Get-StubCommandLines $stubWsl | Where-Object { $_ -like '*--cd ~*' }).Count
    $r = Run-CliArgs @('+new-window', "--target=t3906new$tag$PID")
    Assert ($r.Code -eq 0) "F[$tag]: a plain +new-window exits 0 (got '$($r.Code)' $($r.Text))"
    $deadline = (Get-Date).AddSeconds(15)
    $after = $before
    while ((Get-Date) -lt $deadline -and $after -le $before) {
        Start-Sleep -Milliseconds 250
        $after = @(Get-StubCommandLines $stubWsl | Where-Object { $_ -like '*--cd ~*' }).Count
    }
    $seen = (@(Get-StubCommandLines $stubWsl) | ForEach-Object { ($_ -split 'stub\\')[-1] }) -join ' | '
    Assert ($after -gt $before) "F[$tag]: a plain +new-window on it starts at --cd ~ too (stub processes: $seen)"
    $bare = @(Get-StubCommandLines $stubWsl | Where-Object { $_ -notlike '*--cd*' })
    Assert ($bare.Count -eq 0) "F[$tag]: no WSL pane was started without a Linux folder ($($bare.Count) bare)"
}

Write-Host 'T3770 a starting folder per shell'
if ($NegativeControl) {
    Write-Host 'NEGATIVE CONTROL: the app starts WITHOUT shell-working-directory; section A MUST fail.'
}
Reset-RepoState
Start-TestForegroundWatch
New-TestDesktop | Out-Null

$script:app = $null
try {
    # ================= persistence OFF: plain ConPTY panes ================
    if (-not (Start-App $false)) { Write-TestAssertedNothing -Reason 'GUI did not come up (persistence off)' -Label 'shell-starting-folder'; exit 1 }
    Run-Sections 'off' $false

    if (-not $NegativeControl) {
        # --- D: Settings checks a value as it is typed ---------------------
        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=open')
        Assert ($null -ne $s -and $s.success) 'D: the Settings window opens'
        $cfgBefore = Read-Config

        $t = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=typing', '--page=terminal', '--key=shell-working-directory', "--value=wsl:Ubuntu=C:\src")
        $row = $null
        foreach ($rr in @($t.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        Assert ($null -ne $t -and $t.success -and ($t.data.editing -eq 'shell-working-directory')) "D: typing leaves the field open (editing '$($t.data.editing)')"
        Assert ($null -ne $row -and $row.problem) "D: a Windows folder for a WSL shell shows a problem as it is typed (problem '$($row.problem)')"

        $t = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=typing', '--page=terminal', '--key=shell-working-directory', "--value=wsl:Ubuntu=~/src")
        $row = $null
        foreach ($rr in @($t.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        Assert ($null -ne $row -and -not $row.problem) "D: fixing it to a Linux folder clears the problem before Enter (problem '$($row.problem)')"

        $bad = Join-Path $tmp 'no-such-folder'
        $a = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=list-add', '--key=shell-working-directory', "--value=pwsh.exe=$bad")
        Assert ($null -ne $a -and -not $a.data.ok) "D: Enter refuses a Windows folder that does not exist (ok '$($a.data.ok)')"
        Assert ((Read-Config) -eq $cfgBefore) 'D: and the config file is untouched'

        $a = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=list-add', '--key=shell-working-directory', "--value=pwsh.exe=$elsewhere")
        Assert ($null -ne $a -and $a.data.ok) "D: a good value is accepted (ok '$($a.data.ok)')"
        $cfgAfter = Read-Config
        Assert ($cfgAfter -match [regex]::Escape("shell-working-directory = pwsh.exe=$elsewhere")) 'D: and written to the config file as one more line'
        Assert ($cfgAfter -match [regex]::Escape("shell-working-directory = wsl=$wslFolder")) 'D: next to the values already there'

        # --- E (T3907): type just the folder; a refused one is never dropped --
        # The user's report: with WSL as the shell, a folder typed into this
        # row "never saves". A bare folder was refused ("Write it as
        # shell=folder"), and switching page, Tab or closing Settings then
        # threw the text away with nothing written.
        $c = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=set', '--key=command', "--value=$stubWsl")
        Assert ($null -ne $c -and $c.data.ok) "E: the WSL stub becomes the shell for new windows (ok '$($c.data.ok)')"
        $a = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=list-add', '--key=shell-working-directory', '--value=~/git')
        Assert ($null -ne $a -and $a.data.ok) "E: a bare Linux folder, with no shell= in front, is accepted for the WSL shell (ok '$($a.data.ok)')"
        $cfgE = Read-Config
        Assert ($cfgE -match [regex]::Escape('shell-working-directory = wsl=~/git')) 'E: and written for that shell (wsl=~/git) in the config file'
        $r = Run-CliArgs @('+new-window', "--target=t3907new$PID", "--shell=$stubWsl")
        $hit = Wait-StubCommandLine $stubWsl '*--cd ~/git*'
        Assert ($null -ne $hit) "E: a new WSL window starts in the typed folder, --cd ~/git (exit '$($r.Code)')"

        $t = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=typing', '--page=terminal', '--key=shell-working-directory', '--value=C:\src')
        $row = $null
        foreach ($rr in @($t.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        Assert ($null -ne $row -and $row.problem) "E: a Windows folder for the WSL shell shows its problem as it is typed (problem '$($row.problem)')"
        $cfgHeld = Read-Config
        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=state', '--page=appearance')
        Assert ($s.data.page -eq 'terminal' -and $s.data.editing -eq 'shell-working-directory') "E: switching page holds the refused text in its field (page '$($s.data.page)', editing '$($s.data.editing)')"
        $k = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=key', '--value=tab')
        Assert ($k.data.editing -eq 'shell-working-directory') "E: Tab does not walk off it (editing '$($k.data.editing)')"
        $x = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=close')
        Assert ($x.data.open -and $x.data.editing -eq 'shell-working-directory') "E: closing Settings holds the window open on the refused text (open '$($x.data.open)', editing '$($x.data.editing)')"
        Assert ((Read-Config) -eq $cfgHeld) 'E: and nothing refused reached the config file'
        $e = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=escape')
        Assert ($e.data.open -and -not $e.data.editing) "E: Esc gives the text up, and only Esc (editing '$($e.data.editing)')"
        $x = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=close')
        Assert ($null -ne $x -and -not $x.data.open) "E: then Settings closes (open '$($x.data.open)')"

        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=open')
        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=state', '--page=terminal')
        $row = $null
        foreach ($rr in @($s.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        Assert ($null -ne $row -and (@($row.file_values) -contains 'wsl=~/git')) "E: reopened, the row still shows the saved folder (values '$(@($row.file_values) -join ' | ')')"

        # --- G (T3905): a WSL folder on a Windows drive saves, with a warning --
        # The user: "it should be discouraged to write to windows mount
        # folders". /mnt/<letter> goes through the 9P drive bridge; it is
        # warned (amber), never refused, and nothing here may start WSL.
        $wslBefore = @(Get-CimInstance Win32_Process -Filter "Name='wsl.exe' OR Name='wslhost.exe' OR Name='wslservice.exe'" | Where-Object { $_.ExecutablePath -notlike "$tmp*" } | ForEach-Object { [int]$_.ProcessId })
        Assert ($null -ne $row -and ([string]$row.hint) -match 'Linux home' -and ([string]$row.hint) -match '/mnt/c') "G: the row's hint steers to a Linux-home folder (hint '$($row.hint)')"
        Assert ($null -ne $row -and -not $row.warning) "G: no warning while the values in effect are Linux-home folders (warning '$($row.warning)')"
        $t = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=typing', '--page=terminal', '--key=shell-working-directory', '--value=wsl=/mnt/q/git')
        $row = $null
        foreach ($rr in @($t.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        Assert ($null -ne $row -and -not $row.problem -and ([string]$row.warning) -match 'Windows drive') "G: typing wsl=/mnt/q/git shows the amber Windows-drive note and no problem (warning '$($row.warning)', problem '$($row.problem)')"
        $t = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=typing', '--page=terminal', '--key=shell-working-directory', '--value=wsl=~/git')
        $row = $null
        foreach ($rr in @($t.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        Assert ($null -ne $row -and -not $row.warning) "G: typing wsl=~/git clears it (warning '$($row.warning)')"
        $t = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=typing', '--page=terminal', '--key=shell-working-directory', '--value=/mnt/c')
        $row = $null
        foreach ($rr in @($t.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        Assert ($null -ne $row -and ([string]$row.warning) -match 'Windows drive') "G: a bare /mnt/c for the WSL shell warns too (warning '$($row.warning)')"
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=escape'))
        $a = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=list-add', '--key=shell-working-directory', '--value=wsl=/mnt/q/git')
        Assert ($null -ne $a -and $a.data.ok) "G: Enter saves the warned folder - a warning, not a refusal (ok '$($a.data.ok)')"
        Assert ((Read-Config) -match [regex]::Escape('shell-working-directory = wsl=/mnt/q/git')) 'G: and it is written to the config file'
        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=state', '--page=terminal')
        $row = $null
        foreach ($rr in @($s.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        Assert ($null -ne $row -and ([string]$row.warning) -match 'Windows drive') "G: saved, the row keeps the amber note under the values in effect (warning '$($row.warning)')"
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=close'))
        $r = Run-CliArgs @('+new-window', "--target=t3905new$PID", "--shell=$stubWsl")
        $hit = Wait-StubCommandLine $stubWsl '*--cd /mnt/q/git*'
        Assert ($null -ne $hit) "G: and it is used: a new WSL window starts there (the later wsl= line wins), --cd /mnt/q/git (exit '$($r.Code)')"
        $wslAfter = @(Get-CimInstance Win32_Process -Filter "Name='wsl.exe' OR Name='wslhost.exe' OR Name='wslservice.exe'" | Where-Object { $_.ExecutablePath -notlike "$tmp*" } | ForEach-Object { [int]$_.ProcessId })
        $newWsl = @($wslAfter | Where-Object { $wslBefore -notcontains $_ })
        Assert ($newWsl.Count -eq 0) "G: nothing in the check started the real WSL (new pids '$($newWsl -join ',')')"

        # --- H (T3909): "Start new windows in" follows a WSL shell ---------
        # The user: "if i have wsl for new windows, it shouldn't be starting
        # in anything windows" and "we need a way to type in paths". With the
        # WSL stub still the shell, the row talks Linux and writes that
        # shell's own entry, never the Windows working-directory.
        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=open')
        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=state', '--page=terminal')
        $row = $null
        foreach ($rr in @($s.data.rows)) { if ([string]$rr.key -eq 'working-directory') { $row = $rr } }
        $menu = @($row.menu | Where-Object { $null -ne $_ })
        Assert ($null -ne $row -and [string]$row.display -eq '/mnt/q/git') "H: the row shows the WSL shell's own folder in effect, not the Windows one (display '$($row.display)')"
        Assert ($menu -contains 'Linux home (~)' -and ($menu -join '|') -match 'Type a Linux Folder') "H: its menu offers Linux home (~) and a typed Linux folder (menu '$($menu -join ' | ')')"
        Assert (-not ($menu -contains 'Where Ghoztty was launched') -and -not ($menu -contains 'Home folder') -and -not (($menu -join '|') -match 'Choose Folder')) "H: and nothing Windows: no launch folder, no Windows home, no folder dialog (menu '$($menu -join ' | ')')"
        Assert ($null -ne $row -and ([string]$row.warning) -match 'Windows drive') "H: the /mnt/q folder in effect carries the amber note here too (warning '$($row.warning)')"

        $t = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=typing', '--page=terminal', '--key=working-directory', '--value=C:\src')
        $row = $null
        foreach ($rr in @($t.data.rows)) { if ([string]$rr.key -eq 'working-directory') { $row = $rr } }
        Assert ($t.data.editing -eq 'working-directory' -and $null -ne $row -and $row.problem) "H: typing a Windows folder shows its problem before Enter (problem '$($row.problem)')"
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=escape'))
        $cfgH = Read-Config
        $a = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=set', '--key=working-directory', '--value=C:\src')
        Assert ($null -ne $a -and -not $a.data.ok -and (Read-Config) -eq $cfgH) "H: Enter refuses it and the file is untouched (ok '$($a.data.ok)')"
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=escape'))

        $a = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=set', '--key=working-directory', '--value=~/src2')
        Assert ($null -ne $a -and $a.data.ok) "H: a typed ~/src2 is accepted (ok '$($a.data.ok)')"
        $cfgS = Read-Config
        $wslLines = @(($cfgS -split "`n") | Where-Object { $_ -match '^shell-working-directory = wsl=' })
        Assert ($wslLines.Count -eq 1 -and $wslLines[0].Trim() -eq 'shell-working-directory = wsl=~/src2') "H: written as the WSL shell's one entry, wsl=~/src2 (lines '$($wslLines -join ' | ')')"
        Assert ($cfgS -match [regex]::Escape("working-directory = $global") -and $cfgS -match [regex]::Escape("shell-working-directory = pwsh.exe=$elsewhere")) 'H: the Windows working-directory and the other shells'' entries are left alone'
        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=state', '--page=terminal')
        $row = $null
        foreach ($rr in @($s.data.rows)) { if ([string]$rr.key -eq 'working-directory') { $row = $rr } }
        Assert ($null -ne $row -and [string]$row.display -eq '~/src2' -and -not $row.warning) "H: the row now shows ~/src2, with no warning (display '$($row.display)', warning '$($row.warning)')"
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=close'))
        $r = Run-CliArgs @('+new-window', "--target=t3909new$PID")
        $hit = Wait-StubCommandLine $stubWsl '*--cd ~/src2*'
        Assert ($null -ne $hit) "H: a plain new window starts there, --cd ~/src2 (exit '$($r.Code)')"

        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=open')
        $c = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=choose', '--key=working-directory', '--value=')
        Assert ($null -ne $c -and $c.data.ok) "H: picking Linux home (~) is accepted (ok '$($c.data.ok)')"
        $cfgL = Read-Config
        Assert (-not ($cfgL -match 'shell-working-directory = wsl=') -and $cfgL -match [regex]::Escape("working-directory = $global")) 'H: it drops the WSL entry and leaves the Windows working-directory alone'
        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=state', '--page=terminal')
        $row = $null
        foreach ($rr in @($s.data.rows)) { if ([string]$rr.key -eq 'working-directory') { $row = $rr } }
        Assert ($null -ne $row -and [string]$row.display -eq 'Linux home (~)') "H: and the row reads Linux home (~) (display '$($row.display)')"

        # Back to a Windows shell: the row is the Windows one again.
        $c = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=set', '--key=command', "--value=$stubWin")
        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=state', '--page=terminal')
        $row = $null
        foreach ($rr in @($s.data.rows)) { if ([string]$rr.key -eq 'working-directory') { $row = $rr } }
        $menu = @($row.menu | Where-Object { $null -ne $_ })
        Assert ($null -ne $c -and $c.data.ok -and ($menu -contains 'Where Ghoztty was launched') -and ($menu -contains 'Home folder') -and -not ($menu -contains 'Linux home (~)')) "H: switching the shell back to a Windows one restores the Windows row (menu '$($menu -join ' | ')')"
        Assert ($null -ne $row -and ([string]$row.display) -like '*\global') "H: showing the Windows working-directory again (display '$($row.display)')"

        # --- I (T3910): the row is a shell | folder table ------------------
        # The user: "starting folder for new shell is WEIRD!!!!" - the row
        # was a raw list whose placeholder was the key's own wsl:Ubuntu=~/src
        # syntax. Now each shell is a row with a shell picker and a folder
        # field checked for that shell's family; nobody types shell=.
        $cfgI = Read-Config
        $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=state', '--page=terminal')
        $row = $null
        foreach ($rr in @($s.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        $sf = @($row.shell_folders)
        $pairs = ($sf | ForEach-Object { "$($_.spec)|$($_.folder)|$($_.family)" }) -join ' ; '
        Assert ($null -ne $row -and [string]$row.control -eq 'shell_folders') "I: the row is the shell | folder table, not a raw list (control '$($row.control)')"
        Assert ($sf.Count -eq 2 -and $sf[0].spec -eq 'notwsl.exe' -and (Test-SameDir $sf[0].folder $start) -and $sf[1].spec -eq 'pwsh.exe' -and (Test-SameDir $sf[1].folder $elsewhere)) "I: it shows the file's entries as shell + folder pairs, in file order (rows '$pairs')"
        Assert ($sf.Count -eq 2 -and $sf[1].label -eq 'PowerShell 7 (pwsh.exe)' -and $sf[0].family -eq 'windows') "I: each shell is named the way the Shell menu names it (label '$($sf[1].label)')"
        Assert (-not ([string]$row.hint -match 'shell=folder') -and -not ([string]$row.hint -match '=~/src')) "I: the hint no longer teaches the shell=folder syntax (hint '$($row.hint)')"

        $a = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=shell-folder-add', '--value=wsl:Ubuntu')
        Assert ($null -ne $a -and $a.data.ok -and $a.data.editing -eq 'shell-working-directory') "I: Add a Shell... > WSL: Ubuntu opens a new row's folder field (ok '$($a.data.ok)', editing '$($a.data.editing)')"
        $t = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=typing', '--key=shell-working-directory', '--value=C:\src')
        $row = $null
        foreach ($rr in @($t.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        Assert ($null -ne $row -and $row.problem -and $null -ne $row.shell_folder_edit -and $null -eq $row.shell_folder_edit.at -and $row.shell_folder_edit.spec -eq 'wsl:Ubuntu') "I: a Windows folder in the WSL row's field is refused as it is typed (problem '$($row.problem)')"
        $k = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=key', '--value=enter')
        Assert ($k.data.editing -eq 'shell-working-directory' -and (Read-Config) -eq $cfgI) "I: Enter keeps it in the field and the file is untouched (editing '$($k.data.editing)')"
        $t = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=typing', '--key=shell-working-directory', '--value=~/src')
        $k = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=key', '--value=enter')
        $cfgAdd = Read-Config
        Assert (-not $k.data.editing -and $cfgAdd -match [regex]::Escape('shell-working-directory = wsl:Ubuntu=~/src')) "I: ~/src for WSL: Ubuntu is written as shell-working-directory = wsl:Ubuntu=~/src (editing '$($k.data.editing)')"
        $row = $null
        foreach ($rr in @($k.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        $sf = @($row.shell_folders)
        Assert ($sf.Count -eq 3 -and $sf[2].spec -eq 'wsl:Ubuntu' -and $sf[2].folder -eq '~/src' -and $sf[2].label -eq 'WSL: Ubuntu' -and $sf[2].family -eq 'wsl') "I: and the table gains a WSL: Ubuntu | ~/src row (rows '$(($sf | ForEach-Object { "$($_.spec)|$($_.folder)" }) -join ' ; ')')"

        $bad = Join-Path $tmp 'no-such-folder'
        $e = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=shell-folder-edit', '--index=0')
        $t = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=typing', '--key=shell-working-directory', "--value=$bad")
        $row = $null
        foreach ($rr in @($t.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        Assert ($e.data.ok -and $null -ne $row -and $row.problem -and $row.shell_folder_edit.at -eq 'notwsl.exe') "I: a Windows row's folder field refuses a folder that does not exist (problem '$($row.problem)')"
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=key', '--value=enter'))
        Assert ((Read-Config) -eq $cfgAdd) 'I: and Enter leaves the file untouched'
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=escape'))
        $e = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=shell-folder-edit', '--index=0')
        $t = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=typing', '--key=shell-working-directory', "--value=$near")
        $k = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=key', '--value=enter')
        $lines = @(((Read-Config) -split "`n") | Where-Object { $_ -match '^shell-working-directory = ' } | ForEach-Object { $_.Trim() })
        Assert ($lines.Count -eq 3 -and $lines[0] -eq "shell-working-directory = notwsl.exe=$near") "I: editing a row's folder rewrites that row in place (lines '$($lines -join ' | ')')"

        $c = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=shell-folder-shell', '--index=0', '--value=wsl:Debian')
        Assert ($null -ne $c -and -not $c.data.ok -and $c.data.editing -eq 'shell-working-directory' -and ((Read-Config) -split "`n").Count -eq ($cfgAdd -split "`n").Count) "I: switching a Windows-folder row to WSL: Debian is held in the row's field, not written (ok '$($c.data.ok)', editing '$($c.data.editing)')"
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=escape'))
        $c = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=shell-folder-shell', '--index=1', '--value=cmd.exe')
        $lines = @(((Read-Config) -split "`n") | Where-Object { $_ -match '^shell-working-directory = ' } | ForEach-Object { $_.Trim() })
        Assert ($c.data.ok -and $lines.Count -eq 3 -and $lines[1] -eq "shell-working-directory = cmd.exe=$elsewhere" -and -not (($lines -join '|') -match 'pwsh')) "I: picking Command Prompt for the pwsh row renames that row and keeps its folder (lines '$($lines -join ' | ')')"
        $x = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=shell-folder-remove', '--index=2')
        $lines = @(((Read-Config) -split "`n") | Where-Object { $_ -match '^shell-working-directory = ' } | ForEach-Object { $_.Trim() })
        Assert ($x.data.ok -and $lines.Count -eq 2 -and -not (($lines -join '|') -match 'wsl:Ubuntu')) "I: a row's remove button drops it from the file (lines '$($lines -join ' | ')')"

        # The painted table: its cells are real, clickable hits.
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=reveal', '--key=shell-working-directory'))
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=shot', "--path=$(Join-Path $tmp 'sf-table.png')"))
        $k = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=click', '--value=sf_folder:shell-working-directory')
        $row = $null
        foreach ($rr in @($k.data.rows)) { if ([string]$rr.key -eq 'shell-working-directory') { $row = $rr } }
        Assert ($k.data.ok -and $k.data.editing -eq 'shell-working-directory' -and $row.shell_folder_edit.at -eq 'notwsl.exe') "I: clicking the first row's painted folder cell opens that row's field (ok '$($k.data.ok)', at '$($row.shell_folder_edit.at)')"
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=escape'))
        [void](Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=close'))

        # ================= persistence ON: agent panes ====================
        Reset-RepoState
        if (-not (Start-App $true)) { Write-TestAssertedNothing -Reason 'GUI did not come up (persistence on)' -Label 'shell-starting-folder'; exit 1 }
        Run-Sections 'on' $true

        # ================= F: a default WSL shell, both spawn paths ========
        foreach ($p in @($false, $true)) {
            $tag = $(if ($p) { 'on' } else { 'off' })
            Reset-RepoState
            if (-not (Start-App $p $true)) { Write-TestAssertedNothing -Reason "GUI did not come up (F, persistence $tag)" -Label 'shell-starting-folder'; exit 1 }
            Run-WslDefault $tag
        }
    }

    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'the run never took the interactive desktop'
} catch {
    Write-Host "FAIL  harness error: $_" -ForegroundColor Red
    $script:fail++
} finally {
    Reset-RepoState
    Remove-TestDesktop
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if ($env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @(Get-TestLaunchedPids)
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"
}

# --- stamp (T783) ----------------------------------------------------------
Complete-TestBody
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard shell-starting-folder -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'shell-starting-folder' -MinPass 62
