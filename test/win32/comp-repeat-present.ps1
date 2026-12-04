# T2977 acceptance: a pane whose picture has not changed is not re-presented
# through the composition swap chain.
#
#   powershell -NoProfile -File test\win32\comp-repeat-present.ps1
#   powershell -NoProfile -File test\win32\comp-repeat-present.ps1 -NegativeControl
#
# THE DEFECT. When the renderer is woken but has nothing new to draw - the
# program holds the screen in a DEC 2026 synchronized-output bracket, or a
# resize is waiting for the shell's prompt redraw - the safety bound (T1935,
# 500 ms) still presents "the last frame again". On the WGL path that repeat
# is needed, because SwapBuffers leaves an undefined back buffer. On the
# composition path (the default since T2514) it was three full-frame GPU
# operations - a blit into the interop texture, a copy into the back buffer
# and a Present - of pixels a flip-model chain already keeps on screen. Up to
# twice a second per pane.
#
# THE ORACLE. A debug build logs every repeat decision on the composition path:
#
#   comp repeat present skipped: the chain already shows the frame
#   comp repeat presented
#
# The stub child below opens a synchronized-output bracket and keeps writing
# into it without ever closing it (re-opening it every 300 ms, inside the
# termio thread's 1 s reset), so the renderer wakes on every write, builds
# nothing, and reaches the repeat at the safety bound.
#
# -NegativeControl runs the same thing with GHOZTTY_COMP_REPEAT_PRESENT=1 (a
# debug-only knob that restores the pre-T2977 repeat) and expects the repeats
# back - the proof that the oracle can see the defect at all.
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [switch]$NegativeControl,
    [switch]$Interactive
)

# T351: shared kill helpers; drops an inherited $GHOZTTY_IPC_SOCKET.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
# T1511: the shared scorer; the dot-source arms the run.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')

$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$script:pass = 0
$script:fail = 0
$script:skipped = 0

function Assert([bool]$cond, [string]$label) {
    if ($cond) { Write-Host "  PASS  $label"; $script:pass++ }
    else { Write-Host "  FAIL  $label" -ForegroundColor Red; $script:fail++ }
}

Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null
Assert (Test-Path $Exe) 'ghoztty exe exists in zig-out'

$root = Join-Path $env:TEMP "ghoztty-t2977-repeat-$PID"
New-Item -ItemType Directory -Force $root | Out-Null
$savedLocalAppData = $env:LOCALAPPDATA
$savedKnob = $env:GHOZTTY_COMP_REPEAT_PRESENT
$savedComp = $env:GHOZTTY_COMP_PRESENT
if ($NegativeControl) { $env:GHOZTTY_COMP_REPEAT_PRESENT = '1' }
else { Remove-Item env:GHOZTTY_COMP_REPEAT_PRESENT -ErrorAction SilentlyContinue }
# The composition path is the subject: never let an inherited opt-out move it.
Remove-Item env:GHOZTTY_COMP_PRESENT -ErrorAction SilentlyContinue
[void](Set-GhozttyTestIsolation -Tag 't2977')

# The stub: draw once in the open, then hold the screen in a bracket that is
# never closed while output keeps arriving.
$stub = Join-Path $root 'sync-stub.ps1'
@'
$e = [char]27
[Console]::Write("SYNCSTUB up`r`n")
Start-Sleep -Milliseconds 1500
$deadline = (Get-Date).AddSeconds(90)
$n = 0
while ((Get-Date) -lt $deadline) {
  if (($n % 6) -eq 0) { [Console]::Write("$e[?2026h") }
  [Console]::Write(".")
  $n++
  Start-Sleep -Milliseconds 50
}
'@ | Set-Content -Path $stub -Encoding ASCII

function Get-Repeats([string]$log) {
    $skip = 0; $pres = 0
    foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue)) {
        if ($l -match 'comp repeat present skipped') { $skip++ }
        elseif ($l -match 'comp repeat presented') { $pres++ }
    }
    return [pscustomobject]@{ Skipped = $skip; Presented = $pres }
}

$td = New-TestDesktop -Interactive:$Interactive
try {
    Assert-GhozttyPrivateEndpoint -Exe $Exe

    $state = Join-Path $root 'state'
    New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $state) | Out-Null
    $env:LOCALAPPDATA = $state
    $errlog = Join-Path $root 'stderr.log'

    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
    # persistence: off - the app owns the ConPTY, and nothing is restored.
    $app = Start-OnTestDesktop -Exe $Exe -StdErr $errlog -Arguments @(
        '--config-default-files=false', '--session-persistence=false',
        "--command=powershell.exe -NoProfile -ExecutionPolicy Bypass -File $stub")
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 20000
    Assert ($top -ne [IntPtr]::Zero) 'top-level window appeared'

    if ($top -ne [IntPtr]::Zero) {
        # Let the bracket hold for a while: at the 500 ms safety bound that is
        # a dozen or so repeat decisions.
        $r = Get-Repeats $errlog
        $deadline = (Get-Date).AddSeconds(25)
        while ((Get-Date) -lt $deadline -and ($r.Skipped + $r.Presented) -lt 12) {
            Start-Sleep -Milliseconds 500
            $r = Get-Repeats $errlog
        }
        # The pane must be on the composition path for the question to mean
        # anything; a chain that could not be built says so in the log at the
        # first frame, long before the decisions above.
        $text = (Get-Content $errlog -ErrorAction SilentlyContinue) -join "`n"
        $unavailable = $text -match 'composition present unavailable|falling back to SwapBuffers'
        Assert (-not $unavailable) 'the pane presents through the composition swap chain'
        Write-Host "    repeat decisions: skipped=$($r.Skipped) presented=$($r.Presented)"
        Assert (($r.Skipped + $r.Presented) -ge 6) "the oracle is live: the held pane reached the repeat path ($($r.Skipped + $r.Presented) decisions)"
        if ($NegativeControl) {
            Assert ($r.Presented -ge 6 -and $r.Skipped -eq 0) "NEGATIVE CONTROL: with the knob on, every repeat is presented ($($r.Presented) presented, $($r.Skipped) skipped)"
        } else {
            Assert ($r.Skipped -ge 6) "repeats of an unchanged frame are skipped ($($r.Skipped))"
            # A repeat right after a frame the layout dropped (the window's
            # first sizing) is a real one, so allow a single presented repeat.
            Assert ($r.Presented -le 1) "an unchanged frame is not re-presented through the chain ($($r.Presented) presented)"
        }
        Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'GUI never became visible on the interactive desktop'
    }
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)

    Complete-TestBody  # T1039: the run reached the end of its body
}
finally {
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
    Remove-TestDesktop
    $env:LOCALAPPDATA = $savedLocalAppData
    if ($null -ne $savedKnob) { $env:GHOZTTY_COMP_REPEAT_PRESENT = $savedKnob }
    else { Remove-Item env:GHOZTTY_COMP_REPEAT_PRESENT -ErrorAction SilentlyContinue }
    if ($null -ne $savedComp) { $env:GHOZTTY_COMP_PRESENT = $savedComp }
    else { Remove-Item env:GHOZTTY_COMP_PRESENT -ErrorAction SilentlyContinue }
}

# --- stamp (T783) ----------------------------------------------------------
# Only a clean green run, never a negative control.
if ($script:fail -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard comp-repeat-present -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
