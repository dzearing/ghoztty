# T211 acceptance: the shared test-desktop harness itself.
#
# test/win32/lib/TestDesktop.ps1 is what every other GUI acceptance script is
# about to depend on (T212/T213), so it needs its own coverage: a harness that
# silently stops delivering input or silently captures a blank bitmap would
# turn the whole suite green for the wrong reason.
#
# Each mechanism the harness replaces is exercised end-to-end against a real
# ghoztty on a background desktop, and asserted by OUTCOME read back over IPC
# or from the window tree - never by "the call returned true":
#
#   desktop     the window exists on the test desktop and is NOT enumerable on
#               the interactive one, and nothing we launch ever takes
#               foreground there (the user's actual complaint).
#   coords      both Get-TestWindowRect forms are SCREEN space - including
#               -Client, which picks the client RECTANGLE and still returns it
#               positioned on screen - and it is the same space the input
#               takes. T327 (2026-08-20): that was the unwritten assumption
#               under every click in the suite, stated only inside the C#
#               body. Parked off the screen origin with a negative control,
#               so a 0,0-based rect would turn it red.
#   focus       Focus-TestWindow, which replaces the T86 GrabForeground that
#               cannot work off the input desktop.
#   activation  (T568) Set-TestActiveWindow / Clear-TestActiveWindow - the WRITE
#               side of activation, which the harness had no form of at all: it
#               could read who was active but never move it, so "chrome X shows
#               only while this window has the keyboard" was assertable in one
#               direction only. Both shapes are exercised - nobody holding it
#               (focus really reads back 0) and a sibling top-level holding it -
#               and both are read off the input queue, never off a return value.
#   text        Send-TestText into a terminal -> the characters appear in
#               +read, exactly once (posting WM_CHAR as well as WM_KEYDOWN
#               doubles every character; the T207 spike hit that).
#   latches     (T1535) the same Send-TestText over a queue that already holds
#               shift down and caps lock on - the state this box produces by
#               itself - still types the literal string, and leaves nothing
#               held. Without it the suite's typing means whatever the box's
#               latches happen to say.
#   chords      Send-TestKeys ctrl+shift+t -> a second tab in +list.
#   controls    Send-TestControlText/Key into the rename dialog's EDIT, which
#               is the OPPOSITE convention (standard controls need WM_CHAR,
#               and nothing translates a posted message) -> the window title
#               changes.
#   capture     Get-TestWindowPixels via PrintWindow(PW_RENDERFULLCONTENT),
#               the only capture that survives off the input desktop.
#   limit       and where that capture STOPS: the GhozttyTerminal surface.
#               T214 (2026-08-01) turned the header's prose into three
#               measured assertions - the guard refuses it by class, the
#               forced capture is a flat fill, and the fill does not move when
#               the pane renders. The last two are the negative control for
#               the first: without them the refusal is a superstition.
#               T2884 (2026-12-02): the last two stopped being true. Since
#               T2788 (7b8df1fbc3) a composition pane's GL context lives on a
#               hidden helper, not on the pane HWND, and PW_RENDERFULLCONTENT
#               reads the pane's DirectComposition content - the forced capture
#               came back as the real text on the window's gradient (64 colours
#               on the sample grid, meanLum ~242 on the light theme). With the
#               display asleep it reads something else again (T2830's note), so
#               the forced capture is now a MEASUREMENT printed for T3705, which
#               owns whether the class refusal still stands, and not an assert.
#               T275 (2026-08-11) added a fourth, and it is a PAIR with those:
#               route 0 (`capture-pane`, the app reading back its own
#               renderer) captures the SAME pane at the SAME moment and sees
#               the text. The limit is unrepealed; what changed is that there
#               is now somewhere to send a probe that hits it.
#               T303 (2026-08-20) widened the guard past the one class it knew:
#               PrintWindow sees GDI, not composition, so EVERY WinUI/XAML
#               window (Task Manager measured flat black 1379x1134, 1 color,
#               reported success) captures as nothing. Three more assertions -
#               the bitmap-level refusal fires on a known-flat surface (a
#               GDI-painted solid fill since T2884; the terminal pane was the
#               fixture until it stopped being flat), its
#               message names the cause and the opt-out, and real chrome still
#               sails through, which is the half that keeps a stricter guard
#               from being a broken one.
#
# `-NegativeControl` inverts the three T303 assertions and the class refusal
# beside them; that run must FAIL. Without it the guards are a superstition -
# an assertion that cannot be made to fail proves nothing about the code it
# claims to cover.
#
# The capture assertion carries its own negative control: the SAME probe runs
# against a light-chrome window and a dark-chrome one and must separate them.
# A blank or stale bitmap cannot pass both.
#
# T213 (2026-08-01): that control used to flip `--window-theme=light|dark`,
# and it stopped separating anything. Since T254/T205 the caption band is
# CLIENT-painted by us and derives from `background` (+20 per channel), not
# from the DWM caption `window-theme` used to restyle - so both halves read the
# SAME meanLum 65-71. Note how it failed: the light half went red while the
# dark half stayed GREEN on the identical pixels, because 71 satisfies "< 100".
# A two-sided control is only a control if both sides are asserted against the
# separation, so the halves now assert the gap between them as well.
# Whether `window-theme` SHOULD still reach the caption is a product question,
# filed as T273 - not something this harness gets to decide by measuring.
#
# Only touches ghoztty processes running from this repo's zig-out*.
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

# T351: the shared reset/kill helpers (Stop-RepoGhoztty). Dot-sourced HERE, ahead
# of any isolation setup, because it drops an inherited $GHOZTTY_IPC_SOCKET - a
# test never wants the caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-harnesstest$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Kill-RepoInstances {
    # T351: one shared, path-exact kill (lib\CleanSlate.ps1) instead of a private
    # copy - the filter this replaced also matched a detached instance running from
    # zig-out-release (T53b), and every copy answered "does the agent go too" alone.
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

function Get-Tree {
    $raw = & $exe +list --json 2>$null
    if (-not $raw) { return $null }
    try { return ($raw -join "`n") | ConvertFrom-Json } catch { return $null }
}

function Get-TabCount {
    $j = Get-Tree
    if (-not $j) { return -1 }
    return @($j.data.windows[0].tabs).Count
}

# Mean luminance of the window's CAPTION band, via the harness's only working
# capture path. The caption on purpose: PrintWindow on a background desktop
# returns GDI-painted chrome and NOT the OpenGL terminal surface (see the
# harness header), so a probe aimed at the terminal would read a flat fill and
# "pass" against nothing. Since T254 that band is ours, not DWM's, which is
# exactly why it is capturable at all.
#
# Torn on purpose (T944): this is the harness's own proof that the
# asynchronous PW_RENDERFULLCONTENT path works off the input desktop, and
# dark-menus.ps1 still depends on that path for a window that cannot pose.
# Converting it to -Sync would leave the path it relies on unexercised. A mean
# luminance over the band is also insensitive to the tear - T835's drift moved
# where a line of text ENDS, not how bright a whole band is.
function Measure-TitlebarLuminance([IntPtr]$Window) {
    $shot = Get-TestWindowPixels -Window $Window -TornReason 'harness self-test of the asynchronous capture path itself'
    try {
        # Parenthesised: in a PowerShell array literal the comma binds tighter
        # than `+`, so unbracketed arithmetic concatenates arrays instead.
        $r = @(($shot.Left + 6), ($shot.Top + 6), ($shot.Left + $shot.Width - 6), ($shot.Top + 34))
        # Start the band past any child window at its leading edge (T1404):
        # the pane sidebar is a child that reaches up into the caption band,
        # and a child's pixels are not reliably part of the parent's capture.
        foreach ($c in @($shot.Children)) {
            if ($c.Left -le ($r[0] + 16) -and $c.Right -gt $r[0] -and $c.Top -lt $r[3] -and $c.Bottom -gt $r[1]) { $r[0] = $c.Right }
        }
        return Get-TestBrightness -Shot $shot -Rect $r -Inset 0 -Step 2
    } finally { Close-TestWindowPixels $shot }
}

# ---------------------------------------------------------------------
# Z. the capability declaration (T1100).
#
# Everything above is about what the background desktop CAN do. This section
# is about the harness saying, before a run starts, what it CANNOT - so a
# script whose oracle needs composited pixels or real input reports a SKIP
# naming the missing capability instead of a red the product has to answer
# for. The T1094 sweep produced a cluster of exactly those reds.
#
# Run BEFORE the desktop is created: these are answers about a desktop, not
# calls into one, and the section must not depend on the fixture below it.
# ---------------------------------------------------------------------
. (Join-Path $PSScriptRoot 'lib\DesktopCapability.ps1')
Write-Host ''
Write-Host '-- Z. desktop capability declaration'

$capBg = @{}
foreach ($n in @('chrome-pixels', 'surface-pixels', 'screen-pixels', 'real-input', 'foreground', 'desktop-toasts')) {
    $capBg[$n] = Get-TestDesktopCapability -Name $n
    Write-Host ("  background/{0,-14} available={1} - {2}" -f $n, $capBg[$n].Available, $capBg[$n].Reason)
}
Assert ($capBg['chrome-pixels'].Available) 'chrome pixels ARE declared available on the background desktop'
# The three the desktop cannot do, each measured elsewhere in this file or in
# test-desktop-spike.ps1. Asserted together because the value of the
# declaration is that it is COMPLETE - one capability quietly reading
# available is how a script scores itself against a flat fill.
Assert (-not $capBg['surface-pixels'].Available) 'surface pixels are declared UNAVAILABLE on the background desktop'
Assert (-not $capBg['screen-pixels'].Available) 'screen pixels are declared UNAVAILABLE on the background desktop'
Assert (-not $capBg['real-input'].Available) 'real input is declared UNAVAILABLE on the background desktop'
Assert (-not $capBg['foreground'].Available) 'a foreground window is declared UNAVAILABLE on the background desktop'
Assert (-not $capBg['desktop-toasts'].Available) 'desktop toasts are declared UNAVAILABLE on the background desktop'
# A refusal with no reason is a refusal nobody can act on: the SKIP line a
# script prints is built out of this text.
Assert (@($capBg.Values | Where-Object { -not $_.Reason }).Count -eq 0) 'every capability answer carries a reason'

# The interactive side is PROBED rather than declared - an input lock can take
# real input away on the input desktop too, which is the second half of the
# sweep's reds ('could not take the foreground').
$capFg = Get-TestDesktopCapability -Name real-input -Interactive
Write-Host ("  interactive/real-input available={0} measured={1} - {2}" -f $capFg.Available, $capFg.Measured, $capFg.Reason)
Assert ($capFg.Measured) 'the interactive answer is MEASURED on the box, not assumed'
# The probe's own struct, asserted rather than trusted: SendInput rejects every
# event with ERROR_INVALID_PARAMETER when cbSize disagrees with the OS, and a
# probe that can only answer "unavailable" silently skips every interactive
# script gated on it. It read 48 for weeks (T572).
Assert ([GhozttyDesktopCapability]::InputSize() -eq 40) `
    "the probe's INPUT struct is the 40 bytes the x64 injection API requires (got $([GhozttyDesktopCapability]::InputSize()))"

# Same for the toast answer (T572): it reads the user's Notifications switch
# rather than declaring a fact about the desktop, so it must report Measured.
$capToast = Get-TestDesktopCapability -Name desktop-toasts -Interactive
Write-Host ("  interactive/desktop-toasts available={0} measured={1} - {2}" -f $capToast.Available, $capToast.Measured, $capToast.Reason)
Assert ($capToast.Measured) 'the interactive toast answer is MEASURED on the box, not assumed'

# A typo must not read as 'available': a silent answer to a question nobody
# asked is how a probe scores itself green against a capability that does not
# exist.
$capThrew = $false
try { $null = Get-TestDesktopCapability -Name 'not-a-capability' } catch { $capThrew = $true }
Assert $capThrew 'an unknown capability name throws instead of reading available'

# ---------------------------------------------------------------------
# Z2. Send-TestControlKey cannot be asked for a chord (T1380).
#
# It used to take -Modifiers and drop them silently: the modifier was faked
# with SetKeyboardState on the harness worker thread, whose input queue is not
# attached to the app's, so the app's GetKeyState read nothing held and the
# chord landed as the bare key (measured in T569: Shift+Tab walked FORWARD).
# The parameter is gone, so the trap is a loud binding error rather than an
# assertion that quietly means something else. Pure signature checks - no
# desktop needed, which is why they sit up here with section Z.
# ---------------------------------------------------------------------
Write-Host ''
Write-Host '-- Z2. Send-TestControlKey refuses a chord (T1380)'
$sckParams = (Get-Command Send-TestControlKey).Parameters
Assert ($sckParams.ContainsKey('Control') -and $sckParams.ContainsKey('Key')) `
    'Send-TestControlKey still takes -Control and -Key (the control check below is not vacuous)'
Assert (-not $sckParams.ContainsKey('Modifiers')) `
    'Send-TestControlKey has no -Modifiers parameter for a chord to vanish into'
# The caller's side of the same fact: asking for a chord FAILS, and fails at
# binding - before the body could post anything at a control.
$sckErr = $null
try { $null = Send-TestControlKey -Control ([IntPtr]::Zero) -Key Tab -Modifiers shift } catch { $sckErr = $_ }
Assert ($null -ne $sckErr -and $sckErr.Exception -is [System.Management.Automation.ParameterBindingException]) `
    "a call passing -Modifiers is refused at parameter binding (got: $(if ($sckErr) { $sckErr.Exception.GetType().Name } else { 'no error - the chord was accepted' }))"
# And the C# worker method underneath has no modifier argument either, so the
# trap cannot come back by a caller reaching past the PowerShell wrapper.
$sckOverloads = @([GhozttyTestDesktop].GetMethods() | Where-Object { $_.Name -eq 'SendControlKey' })
Assert ($sckOverloads.Count -eq 1 -and $sckOverloads[0].GetParameters().Count -eq 2) `
    "GhozttyTestDesktop.SendControlKey takes exactly (ctl, vk) ($($sckOverloads.Count) overload(s), $(if ($sckOverloads.Count) { $sckOverloads[0].GetParameters().Count } else { 0 }) params)"

# ---------------------------------------------------------------------
# Z3. A launch never reads the user's own config (T3214).
#
# Run alone, a script inherits the user's real LOCALAPPDATA, and the app reads
# its config from there when XDG_CONFIG_HOME is unset - so the user's
# `macos-window-mode = single` turned every +new-window into a workspace and a
# dozen harnesses red. The decision is pure; asserted both ways, plus what the
# launch helpers actually hand a ghoztty.exe child. No desktop needed.
# ---------------------------------------------------------------------
Write-Host ''
Write-Host '-- Z3. launches get an empty config home instead of the user''s (T3214)'
$cfgReal = 'C:\Users\someone\AppData\Local'
Assert (Test-TestConfigHomeNeeded -XdgConfigHome '' -LocalAppData $cfgReal -RealLocalAppData $cfgReal) `
    'the user''s own LOCALAPPDATA with no XDG_CONFIG_HOME IS isolated (the alone-run shape)'
Assert (Test-TestConfigHomeNeeded -XdgConfigHome $null -LocalAppData 'c:\users\SOMEONE\appdata\local\' -RealLocalAppData $cfgReal) `
    'the comparison ignores case and a trailing separator'
Assert (-not (Test-TestConfigHomeNeeded -XdgConfigHome 'D:\tmp\xdg' -LocalAppData $cfgReal -RealLocalAppData $cfgReal)) `
    'a script that set XDG_CONFIG_HOME keeps its own config (single-window-mode.ps1 shape)'
Assert (-not (Test-TestConfigHomeNeeded -XdgConfigHome '' -LocalAppData 'D:\tmp\worker\local' -RealLocalAppData $cfgReal)) `
    'a private LOCALAPPDATA (a pool worker, new-window-cwd.ps1''s roots) is left as chosen'
# What a real launch on THIS box gets, from the helper the launchers call.
$cfgSavedXdg = $env:XDG_CONFIG_HOME
$cfgSavedLocal = $env:LOCALAPPDATA
Remove-Item Env:XDG_CONFIG_HOME -ErrorAction SilentlyContinue
$env:LOCALAPPDATA = [Environment]::GetFolderPath('LocalApplicationData')
$cfgHome = Get-TestConfigHomeOverride -Exe 'D:\x\zig-out\bin\ghoztty.exe'
$cfgAgent = Get-TestConfigHomeOverride -Exe 'D:\x\zig-out\bin\ghoztty-agent.exe'
$env:LOCALAPPDATA = Join-Path $env:TEMP "ghoztty-cfg-probe-$PID"
$cfgPrivate = Get-TestConfigHomeOverride -Exe 'D:\x\zig-out\bin\ghoztty.exe'
$env:LOCALAPPDATA = $cfgSavedLocal
if ($null -ne $cfgSavedXdg) { $env:XDG_CONFIG_HOME = $cfgSavedXdg }
Assert ($cfgHome -and (Test-Path -LiteralPath (Join-Path $cfgHome 'ghostty')) -and
    @(Get-ChildItem -LiteralPath (Join-Path $cfgHome 'ghostty') -Force).Count -eq 0) `
    "a ghoztty.exe launch under the real LOCALAPPDATA gets an existing, EMPTY config home ($cfgHome)"
# Not "outside LOCALAPPDATA": %TEMP% lives under it on a default box. What has
# to differ is the folder the app reads, <home>\ghostty.
$cfgUserDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'ghostty'
Assert ($cfgHome -and ((Join-Path $cfgHome 'ghostty').TrimEnd('\') -ine $cfgUserDir.TrimEnd('\'))) `
    "the config folder it hands the app is not the user's own ($cfgUserDir)"
Assert ($null -eq $cfgAgent) 'an agent launch is not given one (it reads no config)'
Assert ($null -eq $cfgPrivate) 'a launch under a private LOCALAPPDATA is not given one'
Assert ($env:XDG_CONFIG_HOME -eq $cfgSavedXdg) 'asking the helper leaves this process''s XDG_CONFIG_HOME as it was'

# THE DEMONSTRATION THAT THE SKIP PATH FIRES. A capability check that has only
# ever said 'available' is indistinguishable from one that cannot say anything
# else, so the missing case is CONSTRUCTED and the whole exit path is driven in
# a child process - Assert-TestDesktopCapability exits, so it cannot be called
# in-process here.
$capProbe = Join-Path $env:TEMP ("ghoztty-cap-probe-$PID.ps1")
$capOut = Join-Path $env:TEMP ("ghoztty-cap-probe-$PID.log")
Set-Content -LiteralPath $capProbe -Encoding ASCII -Value @(
    ". (Join-Path '$PSScriptRoot' 'lib\DesktopCapability.ps1')",
    'Assert-TestDesktopCapability -Name real-input -Interactive',
    "'REACHED THE END'"
)
# Written flat rather than inside a try/finally: a top-level try with no catch
# is an unwind path to a green verdict (body-complete-audit.ps1 rule D), and the
# only state worth unwinding here is one env var that is cleared on the next
# line but one - while an unwind at this depth kills the script outright, which
# prints no verdict at all.
$env:GHOZTTY_TEST_FORCE_MISSING_CAPS = 'real-input'
# T1794: -Interactive asks the user-presence gate first; force it absent so
# this child reaches the capability under test. Section B2 covers the gate.
$env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'absent'
$pc = Start-Process -FilePath 'powershell.exe' -PassThru -NoNewWindow -Wait `
    -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $capProbe) `
    -RedirectStandardOutput $capOut
Remove-Item Env:GHOZTTY_TEST_FORCE_MISSING_CAPS -ErrorAction SilentlyContinue
Remove-Item Env:GHOZTTY_TEST_FORCE_USER_PRESENCE -ErrorAction SilentlyContinue
$capText = ''
if (Test-Path -LiteralPath $capOut) { $capText = (Get-Content -LiteralPath $capOut -Raw) }
if ($null -eq $capText) { $capText = '' }
Write-Host "  forced-missing probe: exit $($pc.ExitCode) text=$($capText.Trim())"
Assert ($capText -match 'SKIP ALL: real-input is not available here') `
    'a missing capability prints SKIP ALL naming the capability'
# Exit 0 on purpose: nothing failed. The runner scores the LINE, and
# scripts\suite-run.ps1 section S is the other end of this contract.
Assert ($pc.ExitCode -eq 0) "and exits 0 (got $($pc.ExitCode))"
Assert ($capText -notmatch 'REACHED THE END') 'and stops the run rather than carrying on'

# The other half, and the one that keeps the check from being a blanket skip:
# with the capability present the assert is silent and the body runs.
Set-Content -LiteralPath $capProbe -Encoding ASCII -Value @(
    ". (Join-Path '$PSScriptRoot' 'lib\DesktopCapability.ps1')",
    'Assert-TestDesktopCapability -Name chrome-pixels',
    "'REACHED THE END'"
)
$pc2 = Start-Process -FilePath 'powershell.exe' -PassThru -NoNewWindow -Wait `
    -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $capProbe) `
    -RedirectStandardOutput $capOut
$capText2 = ''
if (Test-Path -LiteralPath $capOut) { $capText2 = (Get-Content -LiteralPath $capOut -Raw) }
if ($null -eq $capText2) { $capText2 = '' }
Assert (($pc2.ExitCode -eq 0) -and ($capText2 -match 'REACHED THE END') -and ($capText2 -notmatch 'SKIP ALL')) `
    'a capability that IS available lets the run continue, silently'
Remove-Item -LiteralPath $capProbe, $capOut -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------------
# B2. USER PRESENCE (T1794).
#
# `-Interactive` used to ask only whether the input desktop COULD be used. On
# 2026-09-27 two input-desktop scripts ran over the user's fullscreen game and
# took its keystrokes. lib\UserPresence.ps1 is the question that was missing.
# Every signal is driven through the PURE decision with constructed inputs -
# no person, no game, no window - and the exit path is driven in a child with
# the forced override, both ways: `present` must skip before the body runs,
# `absent` must let it run, so the gate is shown to fire and shown not to be a
# blanket skip. The child asks for chrome-pixels, which the interactive answer
# grants without probing, so neither child touches the screen.
Write-Host 'B2. user presence gate (T1794)'
$rp = Resolve-UserPresence -IdleSeconds 5 -IdleThreshold 300
Assert ($rp.Present -and $rp.Reason -match 'input 5s ago') "recent input reads present ($($rp.Reason))"
$rp = Resolve-UserPresence -IdleSeconds 900 -IdleThreshold 300
Assert (-not $rp.Present) "long-idle with nothing fullscreen reads absent ($($rp.Reason))"
$rp = Resolve-UserPresence -IdleSeconds -1 -IdleThreshold 300
Assert (-not $rp.Present) 'unknown idle with nothing fullscreen reads absent'
$rp = Resolve-UserPresence -IdleSeconds 900 -ForegroundFullscreen $true -ForegroundDescription 'game, class UnityWndClass'
Assert ($rp.Present -and $rp.Reason -match 'covers its whole monitor') "an idle box with a fullscreen foreign window reads present - a gamepad is not input GetLastInputInfo sees ($($rp.Reason))"
$rp = Resolve-UserPresence -IdleSeconds 900 -ForegroundFullscreen $true -ForegroundOurs $true
Assert (-not $rp.Present) 'a fullscreen window from THIS repo (a test build) is not a person'
$rp = Resolve-UserPresence -IdleSeconds 900 -NotificationState 2
Assert ($rp.Present) 'the shell reporting a fullscreen app (QUNS_BUSY) reads present'
$rp = Resolve-UserPresence -IdleSeconds 900 -NotificationState 2 -ForegroundOurs $true
Assert (-not $rp.Present) 'QUNS_BUSY with our own window in front is our window, not a person'
$rp = Resolve-UserPresence -IdleSeconds 900 -NotificationState 3 -ForegroundOurs $true
Assert ($rp.Present -and $rp.Reason -match 'Direct3D') 'an exclusive Direct3D game reads present even when our window is in front'
$rp = Resolve-UserPresence -IdleSeconds 900 -NotificationState 4
Assert ($rp.Present) 'presentation mode reads present'
$rp = Resolve-UserPresence -IdleSeconds 900 -NotificationState 5
Assert (-not $rp.Present) 'an ordinary accepts-notifications shell state on an idle box reads absent'

# T2633: the own-input ledger. A -Live run's own drag is the session's "last
# input", so the next run (another process) read it as a person and SKIPPED for
# five minutes. Pure cases first: now = tick 1,000,000; the ledger was written
# 10 s ago; its own input ended at 989,000; the person left at 600,000.
$nowU = [datetime]::UtcNow
$led = [pscustomobject]@{ ownTick = 989000; humanTick = 600000; writtenTick = 990000; writtenUtc = $nowU.AddSeconds(-10).ToString('o') }
$ci = Resolve-CarriedHumanIdle -Ledger $led -LastInputTick 989000 -NowTick 1000000 -NowUtc $nowU
Assert ([math]::Abs($ci - 400) -lt 0.01) "a last input that IS the previous run's own reads idle since the person (400s, got $ci)"
$ci = Resolve-CarriedHumanIdle -Ledger $led -LastInputTick 989200 -NowTick 1000000 -NowUtc $nowU
Assert ([math]::Abs($ci - 400) -lt 0.01) "input within the 250 ms slack after the own tick is still the run's own (got $ci)"
$ci = Resolve-CarriedHumanIdle -Ledger $led -LastInputTick 995000 -NowTick 1000000 -NowUtc $nowU
Assert ($ci -eq -1) "NEGATIVE CONTROL: input AFTER the run's own is a person - the ledger does not apply (got $ci)"
$ci = Resolve-CarriedHumanIdle -Ledger $null -LastInputTick 989000 -NowTick 1000000 -NowUtc $nowU
Assert ($ci -eq -1) 'no ledger, no carry'
$old = [pscustomobject]@{ ownTick = 989000; humanTick = 600000; writtenTick = 990000; writtenUtc = $nowU.AddSeconds(-3600).ToString('o') }
$ci = Resolve-CarriedHumanIdle -Ledger $old -LastInputTick 989000 -NowTick 4590000 -NowUtc $nowU
Assert ($ci -eq -1) "a ledger older than 30 minutes is ignored (got $ci)"
$boot = [pscustomobject]@{ ownTick = 989000; humanTick = 600000; writtenTick = 990000; writtenUtc = $nowU.AddSeconds(-10).ToString('o') }
$ci = Resolve-CarriedHumanIdle -Ledger $boot -LastInputTick 50000 -NowTick 60000 -NowUtc $nowU
Assert ($ci -eq -1) "a ledger whose tick and wall clocks disagree (a reboot reset the tick) is ignored (got $ci)"
$wrap = [pscustomobject]@{ ownTick = 4294967000; humanTick = 4294000000; writtenTick = 4294967100; writtenUtc = $nowU.AddSeconds(-2).ToString('o') }
$ci = Resolve-CarriedHumanIdle -Ledger $wrap -LastInputTick 4294967000 -NowTick 1804 -NowUtc $nowU
Assert ($ci -gt 969 -and $ci -lt 970) "the 49.7-day tick wrap reads right (got $ci)"

# Round trip through the file, on the live ticks: nothing is sent, so the
# session's last input is unchanged and IS the "own" tick the ledger records.
$env:GHOZTTY_TEST_OWN_INPUT_LEDGER = Join-Path $env:TEMP ("ghoztty-own-input-ledger-t2633-$PID.json")
Remove-Item -LiteralPath $env:GHOZTTY_TEST_OWN_INPUT_LEDGER -Force -ErrorAction SilentlyContinue
$before = Get-CarriedHumanIdle
Start-OwnInputClock
# The PERSON's idle (T4567): a program's zero-distance nudge (Unreal Editor's,
# every 50 s) is discounted by the input clock, and so is the ledger's carry.
$gT = [GhozttyUserPresence]::LastInputTick(); $nT = [GhozttyUserPresence]::TickNow()
$realIdle = (Get-TickDelta $nT (Get-HumanInputTick -LastInputTick $gT -NowTick $nT).Tick) / 1000.0
Save-OwnInputLedger
$after = Get-CarriedHumanIdle
Assert ($before -eq -1 -and (Test-Path -LiteralPath $env:GHOZTTY_TEST_OWN_INPUT_LEDGER)) "no ledger file reads no carry, and Save-OwnInputLedger writes one (before=$before)"
Assert ($after -ge 0 -and [math]::Abs($after - $realIdle) -lt 2) "the file round trip carries the person's idle across processes (carried=$after real=$realIdle)"
$cp = Get-UserPresence -CarryOwnInput
Assert ($cp.Reason -match "previous test run's own injected input") "Get-UserPresence -CarryOwnInput names the carry in its reason ($($cp.Reason))"
Remove-Item -LiteralPath $env:GHOZTTY_TEST_OWN_INPUT_LEDGER -Force -ErrorAction SilentlyContinue
Remove-Item Env:GHOZTTY_TEST_OWN_INPUT_LEDGER -ErrorAction SilentlyContinue

# The live probe answers on this box without being forced, with a reason.
$live = Get-UserPresence
Write-Host ("  live presence: present={0} - {1}" -f $live.Present, $live.Reason)
Assert (($live.Present -is [bool]) -and $live.Reason -and -not $live.Forced) 'the live probe answers with a reason and is not forced'

$presProbe = Join-Path $env:TEMP ("ghoztty-presence-probe-$PID.ps1")
$presOut = Join-Path $env:TEMP ("ghoztty-presence-probe-$PID.log")
Set-Content -LiteralPath $presProbe -Encoding ASCII -Value @(
    ". (Join-Path '$PSScriptRoot' 'lib\DesktopCapability.ps1')",
    'Assert-TestDesktopCapability -Name chrome-pixels -Interactive',
    "'REACHED THE END'"
)
$presResults = @{}
foreach ($mode in 'present', 'absent') {
    # Flat, not try/finally, for the same reason as the capability probe above.
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = $mode
    $pp = Start-Process -FilePath 'powershell.exe' -PassThru -NoNewWindow -Wait `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $presProbe) `
        -RedirectStandardOutput $presOut
    Remove-Item Env:GHOZTTY_TEST_FORCE_USER_PRESENCE -ErrorAction SilentlyContinue
    $t = ''
    if (Test-Path -LiteralPath $presOut) { $t = (Get-Content -LiteralPath $presOut -Raw) }
    if ($null -eq $t) { $t = '' }
    Write-Host "  forced-$mode probe: exit $($pp.ExitCode) text=$($t.Trim())"
    $presResults[$mode] = @{ Exit = $pp.ExitCode; Text = $t }
}
Assert ($presResults['present'].Text -match 'SKIP ALL: user-absent is not available here - somebody is using this box') `
    'with a person present, an -Interactive script prints SKIP ALL naming user-absent and the reason'
Assert ($presResults['present'].Exit -eq 0) "and exits 0 - the user being there is not a failure (got $($presResults['present'].Exit))"
Assert ($presResults['present'].Text -notmatch 'REACHED THE END') 'and stops before the body, so nothing is started on the input desktop'
Assert (($presResults['absent'].Exit -eq 0) -and ($presResults['absent'].Text -match 'REACHED THE END') -and ($presResults['absent'].Text -notmatch 'SKIP ALL')) `
    'NEGATIVE CONTROL: with nobody present the same script runs its body - the gate is not a blanket skip'
Remove-Item -LiteralPath $presProbe, $presOut -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------------
# C. the capture CONTENT FLOOR (T1128).
#
# Get-TestCaptureContent is what lets a script assert "this is a picture of
# something" instead of discovering months later that its saved screenshot had
# quietly lost two thirds of its bytes. A floor that has only ever been seen
# saying "fine" is indistinguishable from one that cannot say anything else, so
# both sides are constructed here from synthetic bitmaps: no desktop, no app,
# no timing - just the arithmetic, which is the part a caller trusts.
#
# The real committed screenshot is the third case, and the one that matters:
# hero-mode.ps1's floor must clear a window whose terminal glass PrintWindow
# could not read, because that is a documented limit and not a regression.
# ---------------------------------------------------------------------
Write-Host ''
Write-Host '-- C. capture content floor'
Add-Type -AssemblyName System.Drawing
function New-FakeShot($bmp) {
    [pscustomobject]@{ Bitmap = $bmp; Width = $bmp.Width; Height = $bmp.Height; Left = 0; Top = 0 }
}

# The floor is READ OUT OF hero-mode.ps1 rather than restated here. A
# demonstration that carries its own copy of the number stops demonstrating the
# gate the moment somebody tunes the gate.
$heroSrc = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'hero-mode.ps1'))
$mD = [regex]::Match($heroSrc, '\$script:shotFloorDistinct\s*=\s*(\d+)')
$mT = [regex]::Match($heroSrc, '\$script:shotFloorTopShare\s*=\s*([\d.]+)')
Assert ($mD.Success -and $mT.Success) 'hero-mode.ps1 still declares the content floor in one place'
$floorD = if ($mD.Success) { [int]$mD.Groups[1].Value } else { 8 }
$floorT = if ($mT.Success) { [double]$mT.Groups[1].Value } else { 0.90 }
Write-Host "  floor read from hero-mode.ps1: $floorD distinct / $floorT top share"
function Test-Floor($c) { return ($c.Distinct -ge $floorD -and $c.TopShare -le $floorT) }

$flat = New-Object System.Drawing.Bitmap 400, 300
$g = [System.Drawing.Graphics]::FromImage($flat)
$g.Clear([System.Drawing.Color]::FromArgb(32, 34, 40)); $g.Dispose()
$flatC = Get-TestCaptureContent -Shot (New-FakeShot $flat) -Whole
Write-Host "  flat fill: distinct=$($flatC.Distinct) topShare=$([math]::Round($flatC.TopShare,3))"
Assert ($flatC.Distinct -eq 1 -and $flatC.TopShare -eq 1.0) `
    "a flat fill scores 1 distinct / 1.0 top share (got $($flatC.Distinct) / $($flatC.TopShare))"
Assert (-not (Test-Floor $flatC)) `
    "and is BELOW hero-mode.ps1's floor of $floorD distinct / $([math]::Round($floorT * 100))% top share (the gate fires)"

# NEAR-uniform rather than uniform, and this is the case the whole floor is
# for: three small blocks of color on an otherwise flat field. That is enough
# for Test-TestCaptureUniform to answer "not uniform" - it asks only whether
# every sample MATCHES - so the binary check passes it through, and only a
# measure of HOW MUCH is there catches it.
$near = New-Object System.Drawing.Bitmap 400, 300
$g = [System.Drawing.Graphics]::FromImage($near)
$g.Clear([System.Drawing.Color]::FromArgb(32, 34, 40))
$i = 0
foreach ($c in @([System.Drawing.Color]::Red, [System.Drawing.Color]::Lime, [System.Drawing.Color]::Blue)) {
    $br = New-Object System.Drawing.SolidBrush $c
    $g.FillRectangle($br, (20 + $i * 90), 40, 34, 34)
    $br.Dispose()
    $i++
}
$g.Dispose()
$nearShot = New-FakeShot $near
$nearC = Get-TestCaptureContent -Shot $nearShot -Whole
Write-Host "  near-uniform: distinct=$($nearC.Distinct) topShare=$([math]::Round($nearC.TopShare,3))"
Assert (-not (Test-TestCaptureUniform -Shot $nearShot)) `
    'the binary uniform check passes a near-uniform capture through (which is why the floor exists)'
Assert (-not (Test-Floor $nearC)) `
    "and the content floor still fires on it ($($nearC.Distinct) distinct, top $([math]::Round($nearC.TopShare * 100))%)"

# The positive half: a busy bitmap clears the floor, so the gate is not simply
# refusing everything.
$busy = New-Object System.Drawing.Bitmap 400, 300
$g = [System.Drawing.Graphics]::FromImage($busy)
for ($y = 0; $y -lt 300; $y += 4) {
    for ($x = 0; $x -lt 400; $x += 4) {
        $br = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(
            ($x % 200) + 20, ($y % 180) + 30, (($x + $y) % 150) + 40))
        $g.FillRectangle($br, $x, $y, 4, 4)
        $br.Dispose()
    }
}
$g.Dispose()
$busyC = Get-TestCaptureContent -Shot (New-FakeShot $busy) -Whole
Write-Host "  busy: distinct=$($busyC.Distinct) topShare=$([math]::Round($busyC.TopShare,3))"
Assert (Test-Floor $busyC) `
    "a bitmap with real content clears the floor ($($busyC.Distinct) distinct, top $([math]::Round($busyC.TopShare * 100))%)"

# And the committed screenshot itself, which is the calibration this floor was
# set from: the hero window with its terminal glass flat-filled must PASS.
$refPng = Join-Path $PSScriptRoot 'artifacts\hero-mode-t59b.png'
if (Test-Path -LiteralPath $refPng) {
    $refBmp = [System.Drawing.Bitmap]::FromFile($refPng)
    $refC = Get-TestCaptureContent -Shot (New-FakeShot $refBmp) -Whole
    Write-Host "  committed hero screenshot: distinct=$($refC.Distinct) topShare=$([math]::Round($refC.TopShare,3))"
    Assert (Test-Floor $refC) `
        "the committed hero screenshot clears the floor ($($refC.Distinct) distinct, top $([math]::Round($refC.TopShare * 100))%)"
    $refBmp.Dispose()
} else {
    Assert $false "the committed hero screenshot is missing ($refPng)"
}

# --- the thin-band capture (T1282) ------------------------------------------
# A MAXIMIZED ghoztty window, to scale: 3858x2118, black terminal glass over
# almost all of it (PrintWindow cannot read that surface - documented limit),
# and the 40 px caption band across the top, which is the ONLY GDI-painted
# region and the one caption-bar.ps1 section 6 measures.
#
# The old count-bounded grid stepped 160x88 px here and put not one sample row
# inside the band, so `Get-TestWindowPixels` threw "the capture is UNIFORM" on a
# capture that was perfectly good - the red read as a caption regression for as
# long as anyone believed it. Both halves are asserted: the guard must pass this
# shot, AND the old grid must be shown to have missed it, or the fix is a number
# nobody can tell from the one it replaced.
$band = New-Object System.Drawing.Bitmap 3858, 2118
$g = [System.Drawing.Graphics]::FromImage($band)
$g.Clear([System.Drawing.Color]::FromArgb(0, 0, 0))
$br = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(20, 20, 20))
$g.FillRectangle($br, 9, 9, 3840, 40)   # client origin 9,9; 40 px band (32 DIP @ 1.25)
$br.Dispose(); $g.Dispose()
$bandShot = New-FakeShot $band
Assert (-not (Test-TestCaptureUniform -Shot $bandShot)) `
    'the uniform guard PASSES a maximized-window capture whose only painted region is the 40 px caption band'
Assert (Test-TestCaptureUniform -Shot $bandShot -MaxStep 100000) `
    'and the count-bounded grid it replaced called that same capture UNIFORM (the red T1282 re-attributed)'
$band.Dispose()

# --- the same blind spot in the content floor (T1286) -----------------------
# The same maximized window, now with something IN its band: ten 16x20 px marks
# of distinct colors (title text and caption glyphs, abstracted so the sample
# grid hits each one deterministically - 16 px wide is one column at MaxStep 16).
# The old 48x48 grid steps 80x43 px, its rows land at y=8 and y=51, both
# outside the band at 9..48, so it scored this good capture 1 distinct.
$band = New-Object System.Drawing.Bitmap 3858, 2118
$g = [System.Drawing.Graphics]::FromImage($band)
$g.Clear([System.Drawing.Color]::FromArgb(0, 0, 0))
$br = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(20, 20, 20))
$g.FillRectangle($br, 9, 9, 3840, 40); $br.Dispose()
for ($i = 0; $i -lt 10; $i++) {
    $br = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(60 + $i * 18, 60 + $i * 18, 60 + $i * 18))
    $g.FillRectangle($br, (100 + $i * 40), 20, 16, 20)
    $br.Dispose()
}
$g.Dispose()
$bandShot = New-FakeShot $band
$bandC = Get-TestCaptureContent -Shot $bandShot -Whole
$bandOld = Get-TestCaptureContent -Shot $bandShot -Whole -MaxStep 100000
Write-Host "  maximized caption-band shot: distinct=$($bandC.Distinct) topShare=$([math]::Round($bandC.TopShare,3)) (count-bounded grid: $($bandOld.Distinct) / $([math]::Round($bandOld.TopShare,3)))"
Assert ($bandC.Distinct -ge $floorD) `
    "the content score sees a maximized window's caption band ($($bandC.Distinct) distinct >= the $floorD floor)"
Assert ($bandOld.Distinct -lt $floorD) `
    "and the count-bounded grid it replaced called that same capture collapsed ($($bandOld.Distinct) distinct)"
Assert ($bandC.TopShare -gt $floorT) `
    "TopShare stays an AREA fraction however dense the grid ($([math]::Round($bandC.TopShare,3)) > $floorT): floor big windows on Distinct"

# --- the region is always NAMED (T2212) -------------------------------------
# That same shot is the T1115 shape: the caption band is busy, the content
# area under it is blank. Scored whole it clears the floor on chrome alone;
# scored over the content rect it does not. So the three helpers refuse to
# pick the whole capture for a caller that named nothing, and -Rect really
# narrows what they read.
$contentRect = @(9, 60, 3849, 2109)   # screen coords; New-FakeShot origin is 0,0
foreach ($h in @('Get-TestCaptureContent', 'Get-TestDistinctColors', 'Get-TestBrightness')) {
    $threw = $null
    try { [void](& $h -Shot $bandShot) } catch { $threw = "$($_.Exception.Message)" }
    Assert ($threw -match 'no -Rect and no -Whole') "T2212 $h with no region THROWS (got: $threw)"
    $threw = $null
    try { [void](& $h -Shot $bandShot -Whole -Rect $contentRect) } catch { $threw = "$($_.Exception.Message)" }
    Assert ($threw -match 'contradict') "T2212 $h with both -Rect and -Whole THROWS (got: $threw)"
}
$wholeD = Get-TestDistinctColors -Shot $bandShot -Whole -Step 8
$regionD = Get-TestDistinctColors -Shot $bandShot -Rect $contentRect -Step 8
$regionC = Get-TestCaptureContent -Shot $bandShot -Rect $contentRect
$captionC = Get-TestCaptureContent -Shot $bandShot -Rect @(9, 9, 3849, 49) -Inset 0
Write-Host "  T2212 region scoring: whole=$wholeD distinct, content rect=$regionD distinct / content $($regionC.Distinct), caption rect content $($captionC.Distinct)"
Assert ($wholeD -ge $floorD) "T2212 scored WHOLE, chrome alone clears the floor ($wholeD distinct) - the T1115 shape"
Assert ($regionD -eq 1 -and $regionC.Distinct -eq 1) `
    "T2212 scored over the content -Rect, the blank content area reads 1 distinct (Distinct=$regionD, Content=$($regionC.Distinct))"
Assert ($captionC.Distinct -ge $floorD) "T2212 and a -Rect over the caption band sees the band ($($captionC.Distinct) distinct)"
$lumWhole = Get-TestBrightness -Shot $bandShot -Whole -Step 16
$lumContent = Get-TestBrightness -Shot $bandShot -Rect $contentRect -Step 16
Assert ($lumContent -eq 0 -and $lumWhole -ge 0) "T2212 Get-TestBrightness -Rect reads only the black content area ($lumContent; whole $lumWhole)"
$band.Dispose()

$flat.Dispose(); $near.Dispose(); $busy.Dispose()

Kill-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$launched = @()

try {
    # ---------------------------------------------------------------------
    # A. desktop + focus + input, on a LIGHT window (also the bright half of
    #    the capture control).
    # ---------------------------------------------------------------------
    # `--background=ffffff` is the input the caption band actually derives from
    # (Window.paintCaption: bg + 20 per channel). Deliberately NOT
    # `--window-theme=light`, which no longer reaches it - see the header.
    # `--foreground=101010` is load-bearing for the route-0 assertion below and
    # for nothing else: the default foreground is white, so a `--background=
    # ffffff` window renders white on white and its glass really IS one color.
    # Route 0 said so, which is the correct answer and a useless control - the
    # comparison it has to make is against a pane with visible text in it.
    $app = Start-OnTestDesktop -Exe $exe -Arguments @(
        '--session-persistence=false', '--background=ffffff', '--foreground=101010',
        '--window-show-tab-bar=always')
    $launched += $app.Pid
    Start-Sleep -Seconds 3
    if ($app.Process -and $app.Process.HasExited) { Write-Host 'SETUP FAIL: GUI died at launch'; exit 1 }

    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    Assert ($top -ne [IntPtr]::Zero) 'Wait-TestWindow finds the window ON the test desktop'
    if ($top -eq [IntPtr]::Zero) { Write-Host 'SETUP FAIL: no window'; exit 1 }
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) `
        'the window is NOT enumerable on the interactive desktop'

    $pane = Get-TestChildWindow -Window $top -Class 'GhozttyTerminal'
    Assert ($pane -ne [IntPtr]::Zero) 'Get-TestChildWindow finds the terminal surface'

    $r = Get-TestWindowRect -Window $top
    Assert ($r.Width -gt 100 -and $r.Height -gt 100) "Get-TestWindowRect returns a real rect ($($r.Width)x$($r.Height))"

    # --- coords: BOTH rect forms are SCREEN space, and it is the same space
    #     the input takes (T327). Every click in this suite is a screen point
    #     built from one of these rects, so "-Client returns a screen-positioned
    #     client rect" is the assumption under all 147 of them - and it was only
    #     ever written down inside the C# body, where no caller reads it. A
    #     client rect that came back 0,0-based would send every one of those
    #     clicks one client origin up and to the left, which is a silent MISS:
    #     the post succeeds and the assertion after it fails against a working
    #     feature (T318 paid for that once).
    #
    #     Parked off the screen origin first, so the two spaces are far apart
    #     and the check can actually fail. The negative control below is what
    #     proves that: the same offsets read as client-relative land nowhere.
    $homeRect = Get-TestWindowRect -Window $top
    [void](Set-TestWindowPos -Window $top -X 220 -Y 160)
    Start-Sleep -Milliseconds 400
    $wr = Get-TestWindowRect -Window $top
    $cr = Get-TestWindowRect -Window $top -Client
    Assert ($wr.Left -ge 200 -and $wr.Top -ge 140) `
        "coords setup: the window parked off the screen origin ($($wr.Left),$($wr.Top))"
    Assert ($cr.Left -ge $wr.Left -and $cr.Top -ge $wr.Top -and
            $cr.Right -le $wr.Right -and $cr.Bottom -le $wr.Bottom) `
        "-Client returns the client rect INSIDE the window rect, i.e. in the same space ($($cr.Left),$($cr.Top))"
    Assert ($cr.Left -ge 200) `
        "-Client is screen-positioned, not 0,0-based (Left=$($cr.Left))"
    # And it is the space the INPUT takes: Get-TestMouseRoute asks the window
    # the same question Send-TestMouse asks before every post.
    $inClient = Get-TestMouseRoute -Window $top -X ($cr.Left + 8) -Y ($cr.Top + 8)
    Assert ($inClient.Code -ne 0) `
        "a point built off the client rect hit-tests ON the window (code $($inClient.Code))"
    $asIfClient = Get-TestMouseRoute -Window $top -X 8 -Y 8
    Assert ($asIfClient.Code -eq 0) `
        'negative control: the same offset read as CLIENT-relative hit-tests nowhere (HTNOWHERE)'
    [void](Set-TestWindowPos -Window $top -X $homeRect.Left -Y $homeRect.Top)
    Start-Sleep -Milliseconds 400

    # --- focus: what replaces GrabForeground off the input desktop.
    Assert (Focus-TestWindow -Window $top -Child $pane) 'Focus-TestWindow reports focus taken'
    Assert ((Get-TestFocusedWindow -Window $top) -eq ([int64]$pane)) `
        'Get-TestFocusedWindow agrees the pane holds focus'

    # --- text into a TERMINAL: WM_KEYDOWN only. Doubling is the failure mode
    #     to watch for, so it is asserted directly.
    $token = 'harness-ok-42'
    Send-TestText -Window $top -Target $pane -Text "echo $token" | Out-Null
    Send-TestKeys -Window $top -Target $pane -Key Enter | Out-Null
    Start-Sleep -Milliseconds 1200
    $paneName = $null
    $j = Get-Tree
    if ($j) { $paneName = $j.data.windows[0].tabs[0].splits.terminal.name }
    $paneText = ''
    if ($paneName) { $paneText = (& $exe +read --name=$paneName --lines=20 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String) }
    Assert ($paneText -match [regex]::Escape($token)) "Send-TestText delivered '$token' to the terminal"
    Assert (-not ($paneText -match 'hhaarrnneessss')) 'Send-TestText did NOT double characters (no WM_CHAR)'

    # --- LATCHES (T1535): the same send, over an input queue that already
    #     believes shift is held and caps lock is on.
    #
    #     This is not hypothetical box weather. The app reads modifiers with
    #     GetKeyState, which answers from the queue we attach to, and posted
    #     messages never update that queue - so whatever was physically down
    #     when the app's UI thread was created is down for the process's whole
    #     life. On 2026-09-13 the box's left shift read down in 17 of 60
    #     samples with nobody at the keyboard and its caps lock was latched on,
    #     and `remote-disconnect.ps1` section F typed `ping -n 100 127.0.0.1`
    #     into a pane that received `PING -N 100 127.0.0.1`: ping rejects the
    #     uppercase option, printed its usage, exited in milliseconds, and the
    #     red claim read "the pane has no child process" - a harness artifact
    #     wearing a product defect's clothes.
    #
    #     The token is chosen so BOTH latches are visible in the result: shift
    #     turns `-` into `_` and `1` into `!`, caps lock turns the letters over,
    #     and the comparison is case-SENSITIVE (-cmatch) so an uppercase echo
    #     cannot pass.
    $latch = 'latch-1-ok'
    $latchReport = Send-TestTextOverLatches -Window $top -Target $pane `
        -Text "echo $latch" -Modifiers shift -CapsLock
    Send-TestKeys -Window $top -Target $pane -Key Enter | Out-Null
    Start-Sleep -Milliseconds 1200
    Assert ($latchReport -match 'before=[^ ]*shift' -and $latchReport -match 'before=[^=]*caps') `
        "positive control: the app really saw shift+caps before the send ($latchReport)"
    Assert ($latchReport -match 'after=$') `
        "the send left the queue with NOTHING held ($latchReport)"
    $latchText = ''
    if ($paneName) { $latchText = (& $exe +read --name=$paneName --lines=20 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String) }
    $latchOk = ($latchText -cmatch [regex]::Escape($latch))
    if ($NegativeControl) { $latchOk = -not $latchOk }
    Assert $latchOk 'Send-TestText types the literal string over a held shift and caps lock'

    # --- THE CAPTURE LIMIT, measured rather than asserted from the header
    #     (T214). The pane has just echoed a token, so it is definitely
    #     rendering content. Three assertions, in the order that makes the
    #     trap visible:
    #
    #       1. the guard refuses the capture BY CLASS, before anything can be
    #          measured - a flat fill is a valid bitmap, so there is nothing to
    #          detect after the fact;
    #       2. -AllowTerminalSurface gets through, and what comes back is a
    #          flat fill on a pane full of text;
    #       3. it is the SAME flat fill after more text renders.
    #
    #     (2) and (3) are the negative control for (1): they prove the refusal
    #     guards a real limit. They are also the trap itself, stated as a
    #     measurement - a probe here does not fail loudly, it passes against
    #     nothing.
    #     T2884: (2) and (3) went false with T2788 (the pane's content now
    #     reaches PrintWindow with the display lit), so they are printed as
    #     MEASURE lines for T3705 rather than asserted. (1) and route 0 stand.
    # T944: the torn capture is opt-in. A call with neither -Sync nor
    # -TornReason is refused before it reaches the desktop, and a call with
    # both is refused as contradictory - the demonstration that the rule can
    # say something other than "fine".
    $surfaceLimit = 'measuring the renderer-drawn terminal surface limit itself (T214)'
    $tornRefused = $false
    try { Get-TestWindowPixels -Window $top | Out-Null }  # torn-refusal-fixture
    catch { $tornRefused = ($_.Exception.Message -match 'TornReason') }
    if ($NegativeControl) { $tornRefused = -not $tornRefused }
    Assert $tornRefused 'Get-TestWindowPixels REFUSES a capture with neither -Sync nor -TornReason (T944)'
    $bothRefused = $false
    # comp-capture-audit: a refusal fixture - the call throws before any capture is taken
    try { Get-TestWindowPixels -Window $top -Sync -TornReason 'x' | Out-Null }
    catch { $bothRefused = ($_.Exception.Message -match 'contradict') }
    if ($NegativeControl) { $bothRefused = -not $bothRefused }
    Assert $bothRefused 'Get-TestWindowPixels REFUSES -Sync together with -TornReason (T944)'

    $refused = $false
    try { Get-TestWindowPixels -Window $pane -TornReason 'the class refusal is the subject' | Out-Null }
    catch { $refused = ($_.Exception.Message -match 'GhozttyTerminal') }
    if ($NegativeControl) { $refused = -not $refused }
    Assert $refused 'Get-TestWindowPixels REFUSES the GhozttyTerminal surface by class'

    # --- THE SAME LIMIT, ONE CLASS WIDER (T303). The class refusal above knows
    #     one window. Every WinUI/XAML window captures as the same flat fill and
    #     no class list predicts them, so the SECOND guard reads the bitmap: a
    #     non-trivial capture that is one color over its whole interior throws,
    #     after retrying long enough to rule out a window that had not painted.
    #     Fixture: a window whose WM_PAINT is one solid fill, taken through the
    #     same TORN (PW_RENDERFULLCONTENT) route a DirectComposition window is.
    #     It used to be this terminal pane, "known-flat forever" - until T2788
    #     moved the pane's GL context off its HWND and PrintWindow began reading
    #     its composition content (T2884). A fixture whose flatness is a GDI
    #     fact rather than a renderer accident cannot drift that way.
    $uniformRefused = $false
    $uniformMsg = ''
    $flatH = [IntPtr]$td.PaintFixture($true, [uint32]0x00804020)   # COLORREF -> rgb(32,64,128)
    try {
        Assert ($flatH -ne [IntPtr]::Zero) "the known-flat fixture exists on the test desktop ($($td.LastError))"
        try { Get-TestWindowPixels -Window $flatH -TornReason 'the uniform refusal is the subject (T303/T2884)' -UniformTimeoutMs 300 | Out-Null }
        catch { $uniformMsg = $_.Exception.Message; $uniformRefused = ($uniformMsg -match 'UNIFORM') }
    } finally {
        if ($flatH -ne [IntPtr]::Zero) { [void]$td.CloseForeignWindow([long]$flatH) }
    }
    if ($uniformRefused) {
        Write-Host "capture: uniform guard fired - $($uniformMsg.Substring(0, [math]::Min(120, $uniformMsg.Length)))..."
    }
    if ($NegativeControl) { $uniformRefused = -not $uniformRefused }
    Assert $uniformRefused 'Get-TestWindowPixels REFUSES a UNIFORM capture (the WinUI/DirectComposition class of empty)'

    $uniformMentions = ($uniformMsg -match 'DirectComposition') -and ($uniformMsg -match 'AllowUniform')
    if ($NegativeControl) { $uniformMentions = -not $uniformMentions }
    Assert $uniformMentions 'the uniform refusal names DirectComposition and the -AllowUniform opt-out'

    #     ...and the other side of the control, which is the half that would
    #     make this guard worse than nothing: real GDI chrome must sail through
    #     it. A guard that also refuses the captures the suite depends on is not
    #     a stricter harness, it is a broken one.
    $chromeOk = $false
    $chromeErr = ''
    try {
        # T4001: the chrome as shipped (composition) goes through the same uniform guard
        $chromeShot = Get-TestChromePixels -Window $top
        try { $chromeOk = ((Get-TestDistinctColors -Shot $chromeShot -Whole) -ge 8) }
        finally { Close-TestWindowPixels $chromeShot }
    } catch { $chromeErr = $_.Exception.Message }
    if ($chromeErr) { Write-Host "capture: chrome window threw - $chromeErr" }
    if ($NegativeControl) { $chromeOk = -not $chromeOk }
    Assert $chromeOk 'the uniform guard does NOT refuse a real ghoztty chrome window'

    # --- P. what the SYNCHRONOUS capture reads, measured (T1287). The library
    #     used to prefill -Sync captures with a magenta sentinel and promise to
    #     refuse a window that left it untouched. PrintWindow(0) never lets one
    #     survive: it repaints the window through WM_PAINT into its own surface
    #     and copies the whole surface over ours, so a window that paints nothing
    #     comes back solid BLACK. Two fixtures with no WM_PRINTCLIENT arm at all:
    #       1. one whose WM_PAINT fills red captures red - the sync repaint is
    #          WM_PAINT, so it needs no WM_PRINTCLIENT arm to pose;
    #       2. one whose WM_PAINT paints nothing captures black, never sentinel,
    #          and the UNIFORM guard is what refuses it - the only blank check
    #          the synchronous path has.
    #     (1) is the control for (2): the same fixture and route DO carry a fill.
    $redH = [IntPtr]$td.PaintFixture($true, [uint32]255)       # COLORREF 0x0000FF = red
    $blankH = [IntPtr]$td.PaintFixture($false, [uint32]0)
    try {
        Assert ($redH -ne [IntPtr]::Zero -and $blankH -ne [IntPtr]::Zero) "the paint fixtures exist on the test desktop ($($td.LastError))"
        $redRgb = ''
        try {
            # -AllowUniform: one flat fill is this fixture's CORRECT output; the
            # exact 255,0,0 pin is what a dead capture (black) cannot pass.
            $rs = Get-TestWindowPixels -Window $redH -Sync -AllowUniform
            try { $c = $rs.Bitmap.GetPixel([int]($rs.Width / 2), [int]($rs.Height / 2)); $redRgb = "$($c.R),$($c.G),$($c.B)" }
            finally { Close-TestWindowPixels $rs }
        } catch { $redRgb = "threw: $($_.Exception.Message)" }
        Write-Host "capture: WM_PAINT-only red fixture reads $redRgb"
        Assert ($redRgb -eq '255,0,0') "a window with NO WM_PRINTCLIENT arm captures its WM_PAINT fill under -Sync (got $redRgb)"

        $blankRgb = ''
        $bs = Get-TestWindowPixels -Window $blankH -Sync -AllowUniform
        try { $c = $bs.Bitmap.GetPixel([int]($bs.Width / 2), [int]($bs.Height / 2)); $blankRgb = "$($c.R),$($c.G),$($c.B)" }
        finally { Close-TestWindowPixels $bs }
        Write-Host "capture: paints-nothing fixture reads $blankRgb"
        Assert ($blankRgb -eq '0,0,0') "a window that paints nothing captures as PrintWindow's black, not a sentinel (got $blankRgb)"

        $blankRefused = $false
        try { Get-TestWindowPixels -Window $blankH -Sync -UniformTimeoutMs 300 | Out-Null }
        catch { $blankRefused = ($_.Exception.Message -match 'UNIFORM') }
        if ($NegativeControl) { $blankRefused = -not $blankRefused }
        Assert $blankRefused 'the UNIFORM guard is what refuses a -Sync capture of a window that painted nothing'
    } finally {
        if ($redH -ne [IntPtr]::Zero) { [void]$td.CloseForeignWindow([long]$redH) }
        if ($blankH -ne [IntPtr]::Zero) { [void]$td.CloseForeignWindow([long]$blankH) }
    }

    # --- P2. a read of a CHILD window's pixels is told so (T1404). A child
    #     control's paint is missing from about one -Sync capture of its parent
    #     in four to ten (measured on the viewer find card; the numbers are in
    #     Get-TestCaptureChildren's header), and the capture is a valid bitmap
    #     either way. So every shot records its visible children, and a point
    #     or rect read that lands on one WARNS. Fixture: a red parent with a
    #     green WS_CHILD over its right half. Each warning assertion has its
    #     control beside it - a read of the parent's own paint stays silent - so
    #     a reader that warned on everything would fail here too.
    $parentH = [IntPtr]$td.PaintFixture($true, [uint32]0x0000FF)   # red
    $childH = [IntPtr]::Zero
    try {
        if ($parentH -ne [IntPtr]::Zero) { $childH = [IntPtr]$td.PaintFixtureChild([long]$parentH, [uint32]0x00FF00, 120, 40, 100, 80) }
        Assert ($parentH -ne [IntPtr]::Zero -and $childH -ne [IntPtr]::Zero) "the parent+child paint fixture exists ($($td.LastError))"
        $ps = Get-TestWindowPixels -Window $parentH -Sync
        try {
            $kids = @($ps.Children)
            $kid = if ($kids.Count -ge 1) { $kids[0] } else { $null }
            $cr = Get-TestWindowRect -Window $childH
            Assert ($kids.Count -eq 1 -and $kid.Hwnd -eq [int64]$childH -and $kid.Left -eq $cr.Left -and $kid.Right -eq $cr.Right) `
                "the capture records its one child, at the child's SCREEN rect (children=$($kids.Count))"

            $inX = [int](($cr.Left + $cr.Right) / 2); $inY = [int](($cr.Top + $cr.Bottom) / 2)
            $outX = $ps.Left + 30; $outY = $ps.Top + 30

            $w = $null
            [void](Get-TestPixel -Shot $ps -X $outX -Y $outY -WarningVariable w -WarningAction SilentlyContinue)
            $quietOwn = (@($w).Count -eq 0)
            if ($NegativeControl) { $quietOwn = -not $quietOwn }
            Assert $quietOwn 'a read of the window''s OWN paint does not warn'

            $w = $null
            [void](Get-TestPixel -Shot $ps -X $inX -Y $inY -WarningVariable w -WarningAction SilentlyContinue)
            $warned = (@($w).Count -eq 1) -and ("$($w[0])" -match 'CHILD window') -and ("$($w[0])" -match 'T1404')
            if ($w) { Write-Host "capture: child read warned - $("$($w[0])".Substring(0, [math]::Min(110, "$($w[0])".Length)))..." }
            if ($NegativeControl) { $warned = -not $warned }
            Assert $warned 'a Get-TestPixel read inside a child window WARNS, naming the child and T1404'

            $w = $null
            [void](Get-TestPixel -Shot $ps -X $inX -Y $inY -WarningVariable w -WarningAction SilentlyContinue)
            Assert (@($w).Count -eq 0) 'the warning is once per child per shot, not once per pixel'

            $ps.ChildWarned.Clear()
            $w = $null
            [void](Get-TestPixel -Shot $ps -X $inX -Y $inY -ChildOk -WarningVariable w -WarningAction SilentlyContinue)
            Assert (@($w).Count -eq 0) '-ChildOk silences a deliberate child read'

            $w = $null
            [void](Get-TestBrightness -Shot $ps -Rect @($cr.Left, $cr.Top, $cr.Right, $cr.Bottom) -Inset 0 -WarningVariable w -WarningAction SilentlyContinue)
            $bWarned = (@($w).Count -eq 1)
            if ($NegativeControl) { $bWarned = -not $bWarned }
            Assert $bWarned 'a Get-TestBrightness rect over a child window WARNS'

            $ps.ChildWarned.Clear()
            $w = $null
            [void](Get-TestBrightness -Shot $ps -Whole -WarningVariable w -WarningAction SilentlyContinue)
            Assert (@($w).Count -eq 0) 'the whole-shot brightness average is not warned'

            $hit = Get-TestCaptureChild -Shot $ps -X $inX -Y $inY
            $miss = Get-TestCaptureChild -Shot $ps -X $outX -Y $outY
            Assert ($null -ne $hit -and $hit.Hwnd -eq [int64]$childH -and $null -eq $miss) `
                'Get-TestCaptureChild names the child at a point inside it and nothing over the parent''s paint'
        } finally { Close-TestWindowPixels $ps }
    } finally {
        if ($parentH -ne [IntPtr]::Zero) { [void]$td.CloseForeignWindow([long]$parentH) }
    }

    $shot = Get-TestWindowPixels -Window $pane -AllowTerminalSurface -AllowUniform -TornReason $surfaceLimit
    try {
        $surfColors = Get-TestDistinctColors -Shot $shot -Whole
        $surfLum = Get-TestBrightness -Shot $shot -Whole
    } finally { Close-TestWindowPixels $shot }
    # T2884: a MEASUREMENT, not an assert. This used to pin a flat fill (<= 2
    # colours); since T2788 the forced capture reads the pane's composition
    # content with the display lit and something else with it asleep, so no
    # fixed answer holds. T3705 owns re-deciding the class refusal from it.
    Write-Host "MEASURE capture: terminal surface through PrintWindow distinct=$surfColors meanLum=$surfLum (flat fill would be <= 2; T3705)"

    Send-TestText -Window $top -Target $pane -Text 'echo ZZZZZZZZZZZZZZZZ' | Out-Null
    Send-TestKeys -Window $top -Target $pane -Key Enter | Out-Null
    # The claim below is that the fill does NOT move when the terminal renders,
    # so it is only worth anything once the terminal HAS rendered. Wait for the
    # echo in the pane's own text rather than sleeping a flat 1200ms and
    # assuming it (T1372): a capture taken before the output landed would pass
    # against a pane that never repainted.
    $rendered = $false
    $t = ''
    $renderSw = [System.Diagnostics.Stopwatch]::StartNew()
    if ($paneName) {
        while ($renderSw.ElapsedMilliseconds -lt 8000) {
            $t = (& $exe +read --name=$paneName --lines=20 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
            # Two occurrences: the typed command line, then the echo's output.
            # Case-insensitive: the letters are typed as posted keys, and their
            # case is the latch section's subject, not this one's.
            if (([regex]::Matches($t, 'z{16}', 'IgnoreCase')).Count -ge 2) { $rendered = $true; break }
            Start-Sleep -Milliseconds 150
        }
    }
    $renderSw.Stop()
    if (-not $rendered) {
        Write-Host "      pane text at the deadline (last 6 lines):"
        ($t -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 6) | ForEach-Object { Write-Host "        | $_" }
    }
    Assert $rendered "positive control: the pane rendered the new output before the capture (after $([int]$renderSw.ElapsedMilliseconds)ms)"
    $shot2 = Get-TestWindowPixels -Window $pane -AllowTerminalSurface -AllowUniform -TornReason $surfaceLimit
    try {
        $surfColors2 = Get-TestDistinctColors -Shot $shot2 -Whole
        $surfLum2 = Get-TestBrightness -Shot $shot2 -Whole
    } finally { Close-TestWindowPixels $shot2 }
    Write-Host "MEASURE capture: terminal surface after more output distinct=$surfColors2 meanLum=$surfLum2 (was $surfLum; T3705)"

    #       4. ROUTE 0 SEES WHAT PRINTWINDOW CANNOT (T275). Same pane, same
    #          moment: `capture-pane` has the pane's own renderer read back its
    #          offscreen target, and that capture is full of the text the flat
    #          fill above could not see. This is the pair that keeps both facts
    #          true at once - the PrintWindow limit is real and unrepealed, and
    #          there is now a way around it that does not go through PrintWindow
    #          at all. Without it, a future reader has only the refusal and no
    #          idea what to do instead.
    if ($paneName) {
        $route0 = Get-TestPaneCapture -Target $paneName
        $route0Colors = if ($route0) { Get-TestPaneColorCount -Shot $route0 } else { 0 }
        if ($route0) { Close-TestPaneCapture $route0 }
        Write-Host "capture: route 0 (capture-pane) distinct=$route0Colors"
        Assert ($route0Colors -ge 8) `
            "route 0 reads the SAME pane as real content ($route0Colors distinct colors, vs $surfColors2 through PrintWindow)"
    } else {
        Write-Host 'SKIP  route 0 comparison: the pane has no registered name to capture'
        $script:skipped++
    }

    # --- a modifier CHORD: ctrl+shift+t must add a tab.
    Assert ((Get-TabCount) -eq 1) 'setup: one tab before the chord'
    Send-TestKeys -Window $top -Target $pane -Modifiers ctrl,shift -Key T | Out-Null
    Start-Sleep -Milliseconds 1000
    Assert ((Get-TabCount) -eq 2) 'Send-TestKeys ctrl+shift+t fired its keybind (2 tabs)'

    # --- capture, bright half.
    $lightLum = Measure-TitlebarLuminance $top
    Write-Host "capture: light-chrome caption meanLum=$lightLum"
    Assert ($lightLum -gt 150) "Get-TestWindowPixels returns REAL chrome for a light-chrome window (meanLum=$lightLum)"

    # --- standard controls: the rename dialog's EDIT. Opposite convention to
    #     the terminal - WM_CHAR, because nothing translates a posted message.
    $title = 'HarnessTitle'
    Send-TestKeys -Window $top -Target $pane -Modifiers ctrl,shift -Key R | Out-Null
    $dlg = [IntPtr]::Zero
    for ($t = 0; $t -lt 40 -and $dlg -eq [IntPtr]::Zero; $t++) {
        Start-Sleep -Milliseconds 100
        $dlg = Get-TestWindow -ProcessId $app.Pid -Class 'GhozttyRenameDialog'
    }
    Assert ($dlg -ne [IntPtr]::Zero) 'ctrl+shift+r opened the rename dialog'
    if ($dlg -ne [IntPtr]::Zero) {
        $edit = Find-TestWindowEx -Parent $dlg -Class 'EDIT'
        Assert ($edit -ne [IntPtr]::Zero) 'rename dialog EDIT found'

        # --- class filters match the way win32 matches (T687). FindWindowExW
        #     compares a class name case-INSENSITIVELY, and the enumerating
        #     finders here used C# `==`, which does not. The symptom was a
        #     finder that disagreed with the finder beside it: the line above
        #     has always worked with 'EDIT', while Get-TestChildWindow -Class
        #     'EDIT' returned nothing and read as "this dialog has no edit
        #     control". Both spellings, through the case-sensitive path, must
        #     land on the same control the win32 path found.
        $editUpper = Get-TestChildWindow -Window $dlg -Class 'EDIT'
        $editExact = Get-TestChildWindow -Window $dlg -Class 'Edit'
        $editLower = Get-TestChildWindow -Window $dlg -Class 'edit'
        Assert ($editExact -ne [IntPtr]::Zero) 'Get-TestChildWindow -Class Edit finds the rename EDIT'
        Assert ($editUpper -eq $editExact -and $editLower -eq $editExact) `
            "Get-TestChildWindow matches a class case-insensitively (EDIT=$editUpper Edit=$editExact edit=$editLower)"
        Assert ($editExact -eq $edit) 'and it is the same control Find-TestWindowEx returns'
        $kidsUpper = @(Get-TestChildWindows -Window $dlg -Class 'EDIT')
        $kidsExact = @(Get-TestChildWindows -Window $dlg -Class 'Edit')
        Assert ($kidsUpper.Count -eq $kidsExact.Count -and $kidsExact.Count -ge 1) `
            "Get-TestChildWindows matches a class case-insensitively (EDIT=$($kidsUpper.Count) Edit=$($kidsExact.Count))"
        $dlgUpper = Get-TestWindow -ProcessId $app.Pid -Class 'GHOZTTYRENAMEDIALOG'
        Assert ($dlgUpper -eq $dlg) `
            "Get-TestWindow matches a top-level class case-insensitively (got $dlgUpper, want $dlg)"
        $topsUpper = @(Get-TestWindows -ProcessId $app.Pid -Class 'ghozttyrenamedialog')
        Assert ($topsUpper.Count -ge 1) `
            "Get-TestWindows matches a top-level class case-insensitively ($($topsUpper.Count) found)"

        # Get-TestControls is the wrapper the GUI scripts actually reach
        # for, and it is the one that bit T871: -Class 'static' came back
        # empty and eighteen assertions failed describing the dialog
        # rather than the spelling (T876). Assert the insensitivity at
        # that surface too - a wrapper is only as honest as its own test.
        $ctrlsExact = @(Get-TestControls -Window $dlg -Class 'Edit')
        $ctrlsLower = @(Get-TestControls -Window $dlg -Class 'edit')
        Assert ($ctrlsExact.Count -ge 1 -and $ctrlsLower.Count -eq $ctrlsExact.Count) `
            "Get-TestControls matches a class case-insensitively (Edit=$($ctrlsExact.Count) edit=$($ctrlsLower.Count))"
        if ($edit -ne [IntPtr]::Zero) {
            # No ctrl+A first: a modifier chord does NOT survive into a
            # standard control this way. The app TranslateMessage's dialog
            # messages, and translation reads the queue's own key state rather
            # than the state we set for the posted message - so ctrl+a arrives
            # as a literal 'a'. The new text is therefore appended, which is
            # all this assertion needs.
            Send-TestControlText -Control $edit -Text $title | Out-Null
            Start-Sleep -Milliseconds 200
            Send-TestControlKey -Control $edit -Key Enter | Out-Null
            Start-Sleep -Milliseconds 700
            $wt = Get-TestWindowText -Window $top
            Assert ($wt -match [regex]::Escape($title)) `
                "Send-TestControlText typed into a standard control (window title now '$wt')"
        }
    }

    # --- activation, the WRITE side (T568). Everything above moves focus
    #     WITHIN one window; this moves it between windows, and takes it away
    #     entirely. Without it a whole class of chrome claim - "X shows only
    #     while this window has the keyboard" - is assertable in one direction
    #     only, which is why T289 shipped the Activity Monitor's focus ring with
    #     its disappearance half unmeasured.
    #
    #     Asserted by OUTCOME off the input queue, never from the call's return:
    #     GetGUIThreadInfo is the same read Get-TestFocusedWindow/
    #     Get-TestActiveWindow already trust.
    Assert (Focus-TestWindow -Window $top -Child $pane) 'activation setup: the pane holds the keyboard'
    Assert (Clear-TestActiveWindow -Window $top) 'Clear-TestActiveWindow reports the keyboard relinquished'
    [void](Wait-TestFocus -Window $top -Expected ([int64]0))
    $focusNone = Get-TestFocusedWindow -Window $top
    Assert ($focusNone -eq 0) "and the window's GUI thread really holds NO focus (got $focusNone)"
    Assert (Set-TestActiveWindow -Window $top) 'Set-TestActiveWindow reports the window activated again'
    for ($w = 0; $w -lt 20 -and (Get-TestActiveWindow -Window $top) -ne [int64]$top; $w++) { Start-Sleep -Milliseconds 100 }
    Assert ((Get-TestActiveWindow -Window $top) -eq ([int64]$top)) 'and the queue agrees that window is ACTIVE'
    Assert ((Wait-TestFocusedWindow -Window $top) -ne 0) 'and the keyboard is back on it'

    # And it MOVES between two top-level windows of the same GUI thread - the
    # shape a user makes by clicking the window behind. Note what cannot be
    # asserted here and why: both windows share one input queue, so
    # Get-TestFocusedWindow reads the same value for either. ACTIVE is the
    # per-window fact, which is exactly why Get-TestActiveWindow exists.
    & $exe +new-window 2>&1 | Out-Null
    $second = [IntPtr]::Zero
    for ($t = 0; $t -lt 40 -and $second -eq [IntPtr]::Zero; $t++) {
        Start-Sleep -Milliseconds 150
        $second = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow') |
            Where-Object { [int64]$_.Hwnd -ne [int64]$top } |
            ForEach-Object { [IntPtr]$_.Hwnd } | Select-Object -First 1
        if ($null -eq $second) { $second = [IntPtr]::Zero }
    }
    Assert ($second -ne [IntPtr]::Zero) 'activation: a second top-level window exists to move to'
    if ($second -ne [IntPtr]::Zero) {
        Assert (Set-TestActiveWindow -Window $top) 'activation: the first window takes the keyboard'
        Start-Sleep -Milliseconds 300
        Assert ((Get-TestActiveWindow -Window $second) -eq ([int64]$top)) `
            'the SECOND window agrees the first is active (one queue, one active window)'
        Assert (Set-TestActiveWindow -Window $second) 'activation: the second window takes it'
        Start-Sleep -Milliseconds 300
        $activeNow = Get-TestActiveWindow -Window $top
        Assert ($activeNow -eq ([int64]$second)) `
            "activation really MOVED to the other top-level window (active=$activeNow)"
        Assert ($activeNow -ne ([int64]$top)) `
            'negative control: the first window is no longer the active one'
        Send-TestWindowClose -Window $second | Out-Null
        Start-Sleep -Milliseconds 700
        [void](Focus-TestWindow -Window $top -Child $pane)
    }

    Assert (-not ($app.Process -and $app.Process.HasExited)) 'app alive through the whole harness run'
    Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500

    # ---------------------------------------------------------------------
    # B. capture NEGATIVE CONTROL: the same probe on a dark window must land
    #    on the other side of the threshold. A blank (all-black) or stale
    #    bitmap cannot pass both halves.
    # ---------------------------------------------------------------------
    $app2 = Start-OnTestDesktop -Exe $exe -Arguments @(
        '--session-persistence=false', '--background=000000', '--window-show-tab-bar=always')
    $launched += $app2.Pid
    Start-Sleep -Seconds 3
    $top2 = Wait-TestWindow -ProcessId $app2.Pid -Class 'GhozttyWindow'
    Assert ($top2 -ne [IntPtr]::Zero) 'second launch: window found on the test desktop'
    if ($top2 -ne [IntPtr]::Zero) {
        $darkLum = Measure-TitlebarLuminance $top2
        Write-Host "capture: dark-chrome caption meanLum=$darkLum"
        Assert ($darkLum -ge 0 -and $darkLum -lt 100) `
            "capture reads dark chrome as dark (dark meanLum=$darkLum)"
        # The SEPARATION, asserted in its own right. Without this, two halves
        # reading the SAME number can still both be green - which is exactly
        # how the retired window-theme control survived (both sides ~71).
        Assert (($lightLum - $darkLum) -ge 100) `
            "capture SEPARATES the two chromes (light $lightLum - dark $darkLum >= 100)"
    }
    Stop-Process -Id $app2.Pid -Force -ErrorAction SilentlyContinue
    Complete-TestBody  # T1039: the run reached the end of its body
} finally {
    Remove-TestDesktop
    Kill-RepoInstances
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'nothing the harness launched ever became foreground on the interactive desktop'
}

# --- stamp (T783, wired here by T303) --------------------------------------
# A clean green run RECORDS the content of lib\TestDesktop.ps1 and this script,
# so scripts\guard-due.ps1 can answer "has anybody run this against the library
# as it now stands?". Stamped only on a run with no failures AND no skips - a
# skipped section proved less than the whole harness claims - and never on a
# -NegativeControl run, whose whole point is that it fails. Red stays due.
if ($script:fail -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard test-desktop -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
# One scorer owns the wording AND the exit code (T271), so a run that skipped a
# section says so in the line anybody reads (T219) and a run that asserted
# nothing cannot report a pass.
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
