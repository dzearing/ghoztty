# AppState.ps1 - is the Ghoztty app RUNNING, GONE, or WEDGED? (T4145)
#
# The loop's recoveries (go-loop-exec.ps1 recover, the watchdog's last-resort
# branch) used to ask one question - does `+list` answer? - and read "no" as
# "the app is gone". On 2026-12-05 17:12 that was wrong: the installed app was
# alive with its windows up, but half-quit (T4144), so every IPC call answered
# "No running Ghoztty instance found". recover released the lock, and the
# watchdog launched a fresh ghoztty.exe three times in an hour; each copy exited
# at once beside the live one, and the log ended in RECOVERY INEFFECTIVE with
# nothing naming the cause.
#
# So the probe now has a second half. When `+list` fails, look for a process
# running the app's own exe:
#
#   running   +list answered.
#   gone      +list failed and no process runs that exe - launching one is the
#             right recovery.
#   starting  +list failed and the only such process is younger than
#             -StartGraceSeconds - it has not opened its pipe yet; wait.
#   wedged    +list failed and that exe IS running, past the grace. A launch
#             only hands its argv to the wedged instance and exits, so the
#             caller reports it (pid + the app log's last "still waiting"
#             line) and launches nothing. Killing it is never the loop's call:
#             it is the user's terminal.
#
# Functions only, no side effects at load.

# The GUI exe whose process means "an app is running". The CLI twin (.com) is
# never it: that is the probe itself.
function Resolve-GhozttyAppExePath([string]$GhozttyExe) {
    if (-not $GhozttyExe) { return '' }
    $p = $GhozttyExe
    if ($p -match '\.com$') { $p = $p -replace '\.com$', '.exe' }
    if (-not [System.IO.Path]::IsPathRooted($p)) {
        $cmd = Get-Command $p -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { $p = $cmd.Source } else { return '' }
        if ($p -match '\.com$') { $p = $p -replace '\.com$', '.exe' }
    }
    return $p
}

# Processes whose image IS $AppExePath (full-path match, case-insensitive), so a
# dev build or another lane's app with the same file name never counts.
function Get-GhozttyAppProcesses([string]$AppExePath) {
    if (-not $AppExePath) { return @() }
    $name = [System.IO.Path]::GetFileNameWithoutExtension($AppExePath)
    $full = $AppExePath
    try { $full = [System.IO.Path]::GetFullPath($AppExePath) } catch { }
    $out = @()
    foreach ($p in @(Get-Process -Name $name -ErrorAction SilentlyContinue)) {
        $path = $null
        try { $path = $p.Path } catch { $path = $null }
        if ($path -and [string]::Equals($path, $full, [StringComparison]::OrdinalIgnoreCase)) { $out += $p }
    }
    return $out
}

# The app log's last line from $ProcessId that says a request is still waiting
# (win32_ipc's stall report). Tail-only, so a large log costs nothing.
function Get-GhozttyAppStallLine([int]$ProcessId, [string]$LogPath, [int]$TailLines = 4000) {
    if (-not $LogPath -or -not (Test-Path -LiteralPath $LogPath)) { return '' }
    $lines = @()
    try { $lines = @(Get-Content -LiteralPath $LogPath -Tail $TailLines -ErrorAction Stop) } catch { return '' }
    $pidPat = '^\S+\s+' + $ProcessId + '\s'
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        $l = [string]$lines[$i]
        if ($l -match $pidPat -and $l -match 'still waiting|still busy') { return $l.Trim() }
    }
    return ''
}

# One verdict from a `+list` result already in hand (Code/Err), so each caller
# keeps its own IPC wrapper. -Processes is for tests that inject the process view.
function Get-GhozttyAppState {
    param(
        [Parameter(Mandatory)] $ListResult,
        [string]$AppExePath,
        [string]$LogPath = (Join-Path $env:LOCALAPPDATA 'ghoztty\ghoztty.log'),
        [int]$StartGraceSeconds = 30,
        $Processes = $null
    )
    $res = [ordered]@{ State = 'running'; Pid = 0; Pids = @(); AgeSeconds = 0; StallLine = ''; Err = '' }
    if ($ListResult -and $ListResult.Code -eq 0) { return [pscustomobject]$res }
    if ($ListResult -and $ListResult.Err) { $res.Err = [string]$ListResult.Err }

    $procs = if ($null -ne $Processes) { @($Processes) } else { @(Get-GhozttyAppProcesses $AppExePath) }
    if ($procs.Count -eq 0) { $res.State = 'gone'; return [pscustomobject]$res }

    $now = Get-Date
    $oldest = $null; $oldestAge = -1
    foreach ($p in $procs) {
        $age = 0
        try { $age = [int]($now - $p.StartTime).TotalSeconds } catch { $age = [int]::MaxValue }
        if ($age -gt $oldestAge) { $oldestAge = $age; $oldest = $p }
    }
    $res.Pids = @($procs | ForEach-Object { [int]$_.Id })
    $res.Pid = [int]$oldest.Id
    $res.AgeSeconds = $oldestAge
    if ($oldestAge -lt $StartGraceSeconds) { $res.State = 'starting'; return [pscustomobject]$res }
    $res.State = 'wedged'
    $res.StallLine = Get-GhozttyAppStallLine -ProcessId $res.Pid -LogPath $LogPath
    return [pscustomobject]$res
}

# The one sentence both callers print for a wedged app, after their own
# literal `APP WEDGED` label (gate-negatives.ps1 reads labels from the caller).
function Format-GhozttyAppWedged($State, [string]$AppExePath) {
    $s = "$AppExePath is running (pid=$($State.Pid), up $([int]($State.AgeSeconds / 60))m) " +
         "but does not answer +list"
    if ($State.Err) { $s += " ($($State.Err))" }
    $s += ' - not launching another copy: it would hand its argv to the wedged instance and exit. ' +
          'The loop stays down until that app is closed (or quits on its own).'
    if ($State.StallLine) { $s += " Last stall line: $($State.StallLine)" }
    else { $s += ' No still-waiting line in the app log.' }
    return $s
}
