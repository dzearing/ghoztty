# Closing a window with a dialog open acceptance (tracker T3012).
#
# The defect, as a user would describe it: a window that is closed while its
# "Change Window Title" box, its banner editor or its New Window machine picker
# is up does not take that dialog's leftovers with it. The dialog's HWND went
# (Windows destroys an owned popup with its owner) but its heap state and its
# fonts stayed for the life of the app - and the machine picker's pool lease
# and roster subscriptions kept calling back into a picker whose window had
# been freed.
#
# Why: `Window.deinit` (app quit) and `Window.surrenderWindow` dismissed the
# three dialogs, and the user-close path (`close` -> `closeNow` -> `onDestroy`)
# did not. Since T3012 all of them call one function, `Window.dismissDialogs`.
#
# What is measured, per dialog, on a SECOND window (so the app outlives the
# close): open the window, open the dialog on it, `+close` it, wait for the
# HWND to be gone, and compare the app's GDI object count with the count before
# that window existed. The same cycle with NO dialog is the control, so the
# window's own cost cancels out; each dialog is opened and cancelled once on
# the first window beforehand, so a lazily created app-wide resource cannot
# read as a leak.
#
#   A. control: a window opened and closed with no dialog (its GDI delta).
#   B. the rename dialog (palette "Change Window Title"), `+close --force`.
#   C. the banner editor (ctrl+shift+b), `+close --force`.
#   D. the machine chooser (ctrl+shift+n), plain `+close` - parked for undo,
#      then destroyed when the undo runs out.
#   E. the machine chooser again, `+close --force`.
#   `--force` goes straight to `closeNow`, the path every non-undo close
#   takes (undo-timeout off, the restore stand-in, the undo expiring) and the
#   one that dismissed nothing before T3012; the undo park already did.
#   For each of B-E: the dialog HWND is gone, no window of its class is left,
#   and the GDI delta is no larger than the control's. Measured against a
#   build with `dismissDialogs` emptied: B left the rename dialog's font (+1),
#   E left the chooser's five fonts, and C and D stayed at 0 - the banner
#   editor is also dismissed by its pane's own teardown (Surface.deinit, T35)
#   and D's undo park already dismissed. So B and E are the arms with teeth.
#   F. the app survived and no panic reached its log.
#
# Teeth: `-NegativeControl` inverts the GDI assertion to "the dialog cycle
# leaked" - which the fixed build MUST fail.
#
#   powershell -NoProfile -File test\win32\window-close-dialogs.ps1
#
# Runs on a BACKGROUND test desktop and only ever touches ghoztty processes
# running from this repo's zig-out.
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [switch]$NegativeControl,
    [switch]$Interactive
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')

$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not (Test-Path $Exe)) { $Exe = Join-Path $repo 'zig-out\bin\ghoztty.exe' }

$env:GHOZTTY_PIPE_SUFFIX = "-t3012$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class T3012Gui {
    [DllImport("user32.dll")] public static extern uint GetGuiResources(IntPtr hProcess, uint uiFlags);
}
'@

$script:pass = 0
$script:fail = 0
$script:negReached = $false
$script:drove = $false

function Assert([bool]$cond, [string]$name) {
    if ($cond) { Write-Host "  PASS $name"; $script:pass++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:fail++ }
}

function Wait-Cond([scriptblock]$cond, [int]$ms = 8000) {
    $dl = [DateTime]::Now.AddMilliseconds($ms)
    do {
        if (& $cond) { return $true }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::Now -lt $dl)
    return $false
}

function Get-Gdi {
    if ($null -eq $script:proc -or $script:proc.HasExited) { return -1 }
    return [int][T3012Gui]::GetGuiResources($script:procHandle, 0)
}
function Get-UserObjects {
    if ($null -eq $script:proc -or $script:proc.HasExited) { return -1 }
    return [int][T3012Gui]::GetGuiResources($script:procHandle, 1)
}

# The GDI count after the app has had a moment to finish whatever a close
# posts to itself (deferred repaints, the undo expiry): the lowest of a few
# samples, so a transient allocation mid-paint does not read as a leak.
function Get-SettledGdi {
    $best = [int]::MaxValue
    foreach ($i in 1..5) {
        Start-Sleep -Milliseconds 300
        $g = Get-Gdi
        if ($g -ge 0 -and $g -lt $best) { $best = $g }
    }
    return $best
}

function Get-AppWindows {
    return @(Get-TestWindows -ProcessId $script:app.Pid -Class 'GhozttyWindow' | ForEach-Object { [int64]$_.Hwnd })
}

# Every window of a dialog class the app has, hidden ones included, as raw
# handles.
function Get-DialogHwnds([string]$Kind) {
    return @(Get-TestWindows -ProcessId $script:app.Pid -Class $script:dlgClass[$Kind] -AllowHidden | ForEach-Object { [int64]$_.Hwnd })
}

# Open the dialog of $Kind on window $Win (its focused terminal), return its HWND.
function Open-Dialog([IntPtr]$Win, [string]$Kind) {
    [void](Focus-TestWindow -Window $Win)
    [void](Wait-Cond { (Get-TestWindowClass -Window ([IntPtr](Get-TestFocusedWindow -Window $Win))) -eq 'GhozttyTerminal' } 2000)
    $surface = [IntPtr](Get-TestFocusedWindow -Window $Win)
    if ($surface -eq [IntPtr]::Zero -or (Get-TestWindowClass -Window $surface) -ne 'GhozttyTerminal') {
        $surface = Get-TestChildWindow -Window $Win -Class 'GhozttyTerminal'
    }
    $before = Get-DialogHwnds $Kind
    switch ($Kind) {
        'rename' {
            $popup = [IntPtr]::Zero
            foreach ($try in 1..3) {
                if (-not (Send-TestKeys -Window $Win -Target $surface -Modifiers ctrl, shift -Key P)) { continue }
                $popup = Wait-TestWindow -ProcessId $script:app.Pid -Class 'GhozttyCommandPalette' -TimeoutMs 5000
                if ($popup -ne [IntPtr]::Zero) { break }
            }
            if ($popup -eq [IntPtr]::Zero) { Write-Host '  (palette popup not found)'; return [IntPtr]::Zero }
            $palEdit = Find-TestWindowEx -Parent $popup -Class 'EDIT'
            if ($palEdit -eq [IntPtr]::Zero) { Write-Host '  (palette edit not found)'; return [IntPtr]::Zero }
            [void](Send-TestControlText -Control $palEdit -Text 'change window ti')
            [void](Send-TestControlKey -Control $palEdit -Key Enter)
        }
        'banner' { [void](Send-TestKeys -Window $Win -Target $surface -Modifiers ctrl, shift -Key B) }
        'chooser' { [void](Send-TestKeys -Window $Win -Target $surface -Modifiers ctrl, shift -Key N) }
    }
    $found = [IntPtr]::Zero
    [void](Wait-Cond {
        foreach ($h in (Get-DialogHwnds $Kind)) {
            if ($before -notcontains $h) { $script:openedDlg = $h; return $true }
        }
        return $false
    } 5000)
    if ($script:openedDlg) { $found = [IntPtr]$script:openedDlg }
    $script:openedDlg = $null
    return $found
}

$script:dlgClass = @{
    rename  = 'GhozttyRenameDialog'
    banner  = 'GhozttyBannerDialog'
    chooser = 'GhozttyMachineChooser'
}
$script:openedDlg = $null
$script:cycleN = 0

# One cycle: a second window, optionally a dialog on it, `+close`, settle.
# Returns @{ Delta; DlgGone; ClassLeft; Opened; Closed; UserDelta }.
function Invoke-CloseCycle([string]$Kind, [switch]$Force) {
    $script:cycleN++
    $name = "t3012w$($script:cycleN)"
    $g0 = Get-SettledGdi
    $u0 = Get-UserObjects
    $wins0 = Get-AppWindows
    & $Exe +new-window --name=$name 2>$null | Out-Null
    $script:newWin = [IntPtr]::Zero
    [void](Wait-Cond {
        foreach ($h in (Get-AppWindows)) {
            if ($wins0 -notcontains $h) { $script:newWin = [IntPtr]$h; return $true }
        }
        return $false
    } 8000)
    $win = $script:newWin
    $r = @{ Delta = $null; DlgGone = $true; ClassLeft = 0; Opened = $true; Closed = $false; UserDelta = $null; Window = ($win -ne [IntPtr]::Zero) }
    if ($win -eq [IntPtr]::Zero) { return $r }
    # The new window is usable once its terminal pane exists.
    [void](Wait-Cond { (Get-TestChildWindow -Window $win -Class 'GhozttyTerminal') -ne [IntPtr]::Zero } 8000)

    $dlg = [IntPtr]::Zero
    if ($Kind) {
        $dlg = Open-Dialog -Win $win -Kind $Kind
        $r.Opened = ($dlg -ne [IntPtr]::Zero)
    }

    if ($Force) { & $Exe +close --force --target=$name 2>$null | Out-Null }
    else { & $Exe +close --target=$name 2>$null | Out-Null }
    # A plain close parks the window for the undo timeout (5s by default) and
    # destroys it when that runs out: wait for the HWND itself to go.
    $r.Closed = Wait-Cond { -not (Test-TestWindowExists -Window $win) } 15000
    if ($Kind) {
        $r.DlgGone = Wait-Cond { -not (Test-TestWindowExists -Window $dlg) } 3000
        $r.ClassLeft = @(Get-DialogHwnds $Kind).Count
    }
    $r.Delta = (Get-SettledGdi) - $g0
    $r.UserDelta = (Get-UserObjects) - $u0
    return $r
}

# Open a dialog on the FIRST window and cancel it with Escape: warms whatever
# the dialog creates once per app, so the measured cycle sees only per-dialog
# state.
function Invoke-Warmup([IntPtr]$Win, [string]$Kind) {
    $dlg = Open-Dialog -Win $Win -Kind $Kind
    if ($dlg -eq [IntPtr]::Zero) { return $false }
    [void](Wait-Cond { (Find-TestWindowEx -Parent $dlg -Class 'EDIT') -ne [IntPtr]::Zero } 2000)
    $edit = Find-TestWindowEx -Parent $dlg -Class 'EDIT'
    if ($edit -ne [IntPtr]::Zero) {
        [void](Focus-TestWindow -Window $dlg -Child $edit)
        [void](Wait-Cond { [IntPtr](Get-TestFocusedWindow -Window $dlg) -eq $edit } 2000)
        [void](Send-TestKeys -Window $dlg -Target $edit -Key Escape)
    } else {
        [void](Send-TestKeys -Window $dlg -Target $dlg -Key Escape)
    }
    return (Wait-Cond { -not (Test-TestWindowExists -Window $dlg) } 4000)
}

if (-not (Test-Path $Exe)) {
    Write-TestAssertedNothing -Label 'WINDOW CLOSE DIALOGS ACCEPTANCE' -Reason "$Exe not found"
}
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null

$tmp = Join-Path $env:TEMP "ghoztty-t3012-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
$errlog = Join-Path $tmp 'stderr.log'

Write-Host 'T3012 closing a window takes its open dialog with it'
[void](Reset-GhozttyTestState -Exe $Exe -SettleMs 800)
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    $app = Start-OnTestDesktop -Exe $Exe -Arguments @('--session-persistence=false') -StdErr $errlog
    $script:app = $app
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($app.Process -and $app.Process.HasExited) {
        Write-Host 'SETUP FAIL: GUI died at launch'
        Write-TestVerdict -Label 'WINDOW CLOSE DIALOGS ACCEPTANCE' -Pass $script:pass -Fail ($script:fail + 1)
    }
    if ($top -eq [IntPtr]::Zero) {
        Write-Host 'SETUP FAIL: GhozttyWindow not found'
        Write-TestVerdict -Label 'WINDOW CLOSE DIALOGS ACCEPTANCE' -Pass $script:pass -Fail ($script:fail + 1)
    }
    $script:proc = [System.Diagnostics.Process]::GetProcessById($app.Pid)
    $script:procHandle = $script:proc.Handle
    Assert ((Get-Gdi) -gt 0) "the app's GDI count can be read (gdi=$(Get-Gdi))"

    Write-Host ''
    Write-Host '=== warm-up: each dialog opened and cancelled once on the first window ==='
    foreach ($k in 'rename', 'banner', 'chooser') {
        Assert (Invoke-Warmup -Win $top -Kind $k) "warm-up: the $k dialog opened and Escape dismissed it"
    }

    Write-Host ''
    Write-Host '=== A: control - a window opened and closed with no dialog ==='
    [void](Invoke-CloseCycle)   # the first window-open warms the window's own caches
    $ctl = Invoke-CloseCycle
    Assert ($ctl.Window -and $ctl.Closed) 'A the control window opened and +close destroyed it'
    Write-Host "  control: gdi delta=$($ctl.Delta) user delta=$($ctl.UserDelta)"
    $ctlDelta = if ($null -ne $ctl.Delta) { [int]$ctl.Delta } else { 0 }

    $cases = @(
        @{ Tag = 'B'; Kind = 'rename';  Force = $true;  Label = 'the rename dialog, +close --force' },
        @{ Tag = 'C'; Kind = 'banner';  Force = $true;  Label = 'the banner editor, +close --force' },
        @{ Tag = 'D'; Kind = 'chooser'; Force = $false; Label = 'the machine chooser, +close' },
        @{ Tag = 'E'; Kind = 'chooser'; Force = $true;  Label = 'the machine chooser, +close --force' }
    )
    foreach ($c in $cases) {
        Write-Host ''
        Write-Host "=== $($c.Tag): $($c.Label) ==="
        $r = Invoke-CloseCycle -Kind $c.Kind -Force:$c.Force
        Assert ($r.Window) "$($c.Tag) the second window opened"
        Assert ($r.Opened) "$($c.Tag) the $($c.Kind) dialog opened on it"
        Assert ($r.Closed) "$($c.Tag) +close destroyed the window with the dialog up"
        Assert ($r.DlgGone) "$($c.Tag) the dialog's window is gone"
        Assert ($r.ClassLeft -eq 0) "$($c.Tag) no $($script:dlgClass[$c.Kind]) window is left ($($r.ClassLeft))"
        Write-Host "  $($c.Tag): gdi delta=$($r.Delta) (control $ctlDelta) user delta=$($r.UserDelta)"
        if ($NegativeControl) {
            $script:negReached = $true
            Write-Host 'NEGATIVE CONTROL: asserting the dialog cycle LEAKED GDI objects (pre-T3012) - this run MUST fail'
            Assert ($null -ne $r.Delta -and $r.Delta -gt $ctlDelta) "$($c.Tag) (inverted): the dialog's GDI objects outlived the window (delta=$($r.Delta) control=$ctlDelta)"
        } else {
            Assert ($null -ne $r.Delta -and $r.Delta -le $ctlDelta) "$($c.Tag) no GDI object outlived the window beyond the control (delta=$($r.Delta) control=$ctlDelta)"
        }
    }

    Write-Host ''
    Write-Host '=== F: the app survived ==='
    Assert (Test-TestWindowExists -Window $top) 'F the first window is still open'
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'F the app survived the whole drive'
    Assert (-not (Select-String -Path $errlog -Pattern 'panic:' -Quiet)) 'F no panic reached the app log'
    $script:drove = $true
    Complete-TestBody
} finally {
    Remove-TestDesktop
    [void](Reset-GhozttyTestState -Exe $Exe -SettleMs 800)
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @(Get-TestLaunchedPids)
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    Assert ($launched.Count -gt 0) 'the run actually launched apps on the test desktop'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'
}

Assert $script:drove 'the drive ran to the end (nothing threw out of it)'
if ($NegativeControl -and -not $script:negReached) {
    Assert $false 'NEGATIVE CONTROL never reached its inverted assertion'
}

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard window-close-dialogs -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $($_.ToString())" }
}

Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
Write-TestVerdict -Label 'WINDOW CLOSE DIALOGS ACCEPTANCE' -Pass $script:pass -Fail $script:fail
