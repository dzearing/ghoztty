# @parallel-unsafe - C3 ("the pane draws") read red beside three other workers
# and green alone on 2026-11-23 (T2032's run): its draw probe is starved by box
# load, so it runs one at a time.
# Window-chrome composition host acceptance (tracker T2508, T2360 step 4a).
#
# THE CHANGE: a top-level window can carry a DirectComposition target
# (topmost=FALSE: under the pane child windows) with a Direct2D device context
# over a hardware-then-WARP D3D11 device, ready for the chrome painters to move
# onto (src/apprt/win32/chrome_comp.zig). It is opt-in while it is proven:
# GHOZTTY_COMP_CHROME=1. No visual is attached in a normal run - the first
# visual on that target covers the window's GDI chrome, which is T2509's step.
#
# THE CONTRACT this asserts:
#
#   A. Knob on: every window logs the host ready with target_hr and d2d_hr
#      both S_OK and the adapter it got (hardware or warp), and the windows
#      keep working - two windows, a split, a resize, text drawn, no failure.
#   B. A lost device is noticed on the next paint and the whole host is
#      rebuilt (debug seam GHOZTTY_COMP_CHROME_FORCE_LOSS=1 reports the first
#      check as lost): the loss line, then a second ready line with rebuilds=1.
#   C. The Direct2D context can draw into what the compositor shows: the debug
#      test fill (GHOZTTY_COMP_CHROME_TEST_FILL=1) is drawn through it into a
#      composition surface and attached without error.
#   D. Negative control: knob off (GHOZTTY_COMP_CHROME=0, the opt-out since
#      T3954), nothing is created and nothing is logged.
#   I. (T3954) The default: no knob at all, every window builds its host.
#   E. No redirection surface (T2548): with GHOZTTY_COMP_NOREDIR=1 beside the
#      chrome and present knobs, every window is created WITHOUT one
#      (WS_EX_NOREDIRECTIONBITMAP on the top-level), puts the backstop up, and
#      keeps working - a split, a resize, a viewer pane (its GDI chrome is a
#      layered child), no failure.
#      E7 (T2576) audits it: every visible child window has a layer of its
#      own (or sits under one), bar the two GPU-presented pane classes.
#   F. The gate: NOREDIR without GHOZTTY_COMP_PRESENT (panes on OpenGL child
#      windows, which draw into the surface it would remove) leaves the window
#      redirected and says nothing about it.
#   J. (T4418) The default: no knob at all, every window is created WITHOUT
#      a redirection surface (chrome host + composition present are both
#      defaults), and its panes draw.
#   K. (T4418) The opt-out: GHOZTTY_COMP_NOREDIR=0 with everything else at its
#      default keeps the redirection surface, and the chrome host is built.
#   G. (T2576) Single-window mode: a viewer split into a PARKED workspace is
#      made under the park host with no layer; putting that workspace on show
#      hands it the no-redirection window, and the same audit must pass.
#
#   L. (T4427) The flat pane style with no redirection surface: the flat desk
#      goes on the desk visual with the pane headers in it, so the caption
#      band goes up beside it - a composed capture (Get-TestChromePixels, a
#      DWM copy) reads the caption buttons' ink. Before T4427 the headers kept
#      the flat window on GDI and the whole caption row was not on screen.
#      M is its negative control: GHOZTTY_TEST_FLAT_HEADERS_GDI=1 (a seam
#      build) restores the old exclusion, and the same read must come back
#      empty.
#
# NOT asserted here: the on-screen ORDER (fill above the GDI chrome, below the
# panes). This harness runs on a background desktop, which DWM never composes
# and Windows.Graphics.Capture refuses (T2463). That half is
# scripts\comp-chrome-onscreen.ps1, which films a ghost window.
#
#   powershell -NoProfile -File test\win32\comp-chrome.ps1

param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [switch]$Interactive
)

$ErrorActionPreference = 'Continue'
Set-StrictMode -Off

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')
. (Join-Path $PSScriptRoot 'lib\HarnessLeak.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:passes = 0
$script:failures = 0
function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name"; $script:failures++ }
}

if (-not (Test-Path $Exe)) { "SETUP FAIL: $Exe not found - build it first"; exit 2 }

$root = Join-Path $env:TEMP "ghoztty-comp-chrome-$PID"
$savedLocalAppData = $env:LOCALAPPDATA
$knobs = 'GHOZTTY_COMP_CHROME', 'GHOZTTY_COMP_CHROME_FORCE_LOSS', 'GHOZTTY_COMP_CHROME_TEST_FILL',
    'GHOZTTY_COMP_PRESENT', 'GHOZTTY_COMP_NOREDIR', 'GHOZTTY_TEST_FLAT_HEADERS_GDI'
$saved = @{}
foreach ($k in $knobs) { $saved[$k] = [Environment]::GetEnvironmentVariable($k) }

function Set-Knobs($on, $loss, $fill, $present, $noredir) {
    # The composition present is the default since T2514: an arm that does
    # not ask for it gets the explicit opt-out, as it had before the flip.
    # 'unset' leaves it out entirely, so the arm reads the app's default.
    if ($present -eq 'unset') { $present = $null } elseif (-not $present) { $present = '0' }
    # The chrome host is the default since T3954: an arm that does not ask
    # for it gets the explicit opt-out; 'unset' leaves the knob out entirely.
    if ($on -eq 'unset') { $on = $null } elseif (-not $on) { $on = '0' }
    $vals = @{ GHOZTTY_COMP_CHROME = $on; GHOZTTY_COMP_CHROME_FORCE_LOSS = $loss; GHOZTTY_COMP_CHROME_TEST_FILL = $fill
        GHOZTTY_COMP_PRESENT = $present; GHOZTTY_COMP_NOREDIR = $noredir }
    foreach ($k in $knobs) {
        if ($vals[$k]) { Set-Item "env:$k" $vals[$k] }
        else { Remove-Item "env:$k" -ErrorAction SilentlyContinue }
    }
}

[void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
New-Item -ItemType Directory -Force $root | Out-Null

[void](Set-GhozttyTestIsolation -Tag 'compchrome')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null

Register-RepoBuildTeardown -Exe $Exe | Out-Null
$td = New-TestDesktop -Interactive:$Interactive

function Get-Win($target) {
    $json = (& $Exe +list --json 2>$null | Out-String).Trim()
    if (-not $json) { return $null }
    try { $data = ($json | ConvertFrom-Json).data } catch { return $null }
    foreach ($w in $data.windows) { if ($w.target -eq $target) { return $w } }
    return $null
}

function Wait-Win($target) {
    for ($t = 0; $t -lt 50; $t++) {
        $w = Get-Win $target
        if ($w) { return $w }
        Start-Sleep -Milliseconds 200
    }
    return $null
}

function Read-Text($path) {
    if (Test-Path $path) { return [string](Get-Content $path -Raw -ErrorAction SilentlyContinue) }
    return ''
}

function Wait-Count($path, $pattern, $n, $timeoutMs) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        if ((Count-Log $path $pattern) -ge $n) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

function Count-Log($path, $pattern) {
    return ([regex]::Matches((Read-Text $path), $pattern)).Count
}

function Test-DrawsText($target) {
    for ($t = 0; $t -lt 40; $t++) {
        $shot = Get-TestPaneCapture -Target $target
        if ($shot) {
            $colors = Get-TestPaneColorCount -Shot $shot
            Close-TestPaneCapture $shot
            return ($colors -ge 8)
        }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

$readyLine = 'chrome composition host ready: target_hr=0x00000000 d2d_hr=0x00000000 adapter=(hardware|warp)'
$anyHost = 'chrome composition'
# T3309: Host.deinit logs what its final Release() of the DComp device left.
$teardownLine = 'chrome composition host torn down: dcomp_refs_left=\d+'
$teardownLeak = 'chrome composition host torn down: dcomp_refs_left=[1-9]'
$unavailLine = 'chrome composition host unavailable'

function Start-Arm($name, [string[]]$Extra = @()) {
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
    $dir = Join-Path $root $name
    New-Item -ItemType Directory -Force $dir | Out-Null
    $env:LOCALAPPDATA = $dir
    $err = Join-Path $dir 'stderr.txt'
    $app = Start-OnTestDesktop -Exe $Exe -Arguments (@(
        '--config-default-files=false', '--session-persistence=false',
        "--title=t2508-$name") + $Extra) -StdErr $err
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 30000
    & $Exe +new-window "--target=chrome$name" | Out-Null
    $win = Wait-Win "chrome$name"
    return [pscustomobject]@{ App = $app; Err = $err; Top = $top; Win = $win; Target = "chrome$name" }
}

function Test-Alive($arm) { return ($arm.App.Process -and -not $arm.App.Process.HasExited) }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CcStyle {
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
    public static bool NoRedir(IntPtr h) { return (GetWindowLong(h, -20) & 0x00200000) != 0; }

    // T2576: every visible child window of a top-level with no redirection
    // surface must have a surface of its own - be layered, or sit under a
    // layered ancestor below the top-level - or be one of the two classes
    // that present on the GPU and paint nothing with GDI. Anything else
    // composes black. Returns the offenders ("class@hwnd") and counts what
    // it checked.
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    public static string ClassOf(IntPtr h) { var sb = new System.Text.StringBuilder(256); GetClassName(h, sb, 256); return sb.ToString(); }
    public static int Checked;
    public static int Layered;
    public static string[] Unlayered(IntPtr top) {
        var bad = new System.Collections.Generic.List<string>();
        Checked = 0; Layered = 0;
        EnumChildWindows(top, (h, l) => {
            if (!IsWindowVisible(h)) return true;
            Checked++;
            string cls = ClassOf(h);
            if (cls == "GhozttyTerminal" || cls == "GhozttyPresenter") return true;
            for (IntPtr w = h; w != IntPtr.Zero && w != top; w = GetParent(w)) {
                if ((GetWindowLong(w, -20) & 0x00080000) != 0) { Layered++; return true; }
            }
            bad.Add(cls + "@0x" + h.ToInt64().ToString("x"));
            return true;
        }, IntPtr.Zero);
        return bad.ToArray();
    }
    public static int CountClass(IntPtr top, string want) {
        int n = 0;
        EnumChildWindows(top, (h, l) => { if (IsWindowVisible(h) && ClassOf(h) == want) n++; return true; }, IntPtr.Zero);
        return n;
    }
}
'@

# The T2576 audit over a no-redirection window, as one assertion.
function Assert-ChildrenLayered($label, $top, $wantViewer) {
    $bad = @([CcStyle]::Unlayered($top))
    $viewers = [CcStyle]::CountClass($top, 'GhozttyViewer')
    "  audit: $([CcStyle]::Checked) visible children, $([CcStyle]::Layered) on a layer, $viewers viewer host(s)"
    if ($bad.Count -gt 0) { "  unlayered: $($bad -join ', ')" }
    Assert "$label every visible GDI child has a layer of its own ($($bad.Count) without)" `
        ($bad.Count -eq 0 -and [CcStyle]::Checked -gt 0 -and (-not $wantViewer -or $viewers -ge 1))
}

$noredirLine = 'window created with no redirection surface'
$backstopLine = 'chrome backstop attached: rgb=0x[0-9a-f]{6}'

try {
    # ========================================================================
    "== A: knob on, every window builds its chrome host and keeps working"
    # ========================================================================
    Set-Knobs '1' $null $null
    $a = Start-Arm 'a'
    Assert "A0 the arm's windows came up" ($a.Top -ne [IntPtr]::Zero -and $null -ne $a.Win)
    Assert "A1 both windows logged the host ready, S_OK twice, adapter named ($(Count-Log $a.Err $readyLine))" `
        (Wait-Count $a.Err $readyLine 2 15000)
    $m = [regex]::Match((Read-Text $a.Err), $readyLine)
    if ($m.Success) { "  adapter: $($m.Groups[1].Value)" }
    & $Exe +split "--target=$($a.Target)" '--direction=right' '--name=chroma2' 2>$null | Out-Null
    for ($i = 0; $i -lt 3; $i++) {
        & $Exe +send-keys "--target=$($a.Target)" "echo comp-chrome-t2508-$i" Enter 2>$null | Out-Null
        Start-Sleep -Milliseconds 250
    }
    if ($a.Top -ne [IntPtr]::Zero) {
        [void](Set-TestWindowSize -Window $a.Top -Width 1100 -Height 700)
        Start-Sleep -Milliseconds 500
        [void](Set-TestWindowSize -Window $a.Top -Width 800 -Height 520)
        Start-Sleep -Milliseconds 500
    }
    Assert "A2 the app is still running" (Test-Alive $a)
    Assert "A3 a split does not build a second host for the same window" ((Count-Log $a.Err $readyLine) -eq 2)
    Assert "A4 nothing failed or was lost" `
        ((Count-Log $a.Err $unavailLine) -eq 0 -and (Count-Log $a.Err 'chrome composition device lost') -eq 0)
    Assert "A5 the panes still draw text" ((Test-DrawsText $a.Target) -and (Test-DrawsText 'chroma2'))
    Assert "A6 no test fill without its seam" ((Count-Log $a.Err 'test fill') -eq 0)

    # ========================================================================
    "== B: a lost device is noticed on paint and the host rebuilt"
    # ========================================================================
    Set-Knobs '1' '1' $null
    $b = Start-Arm 'b'
    Assert "B0 the arm's windows came up" ($b.Top -ne [IntPtr]::Zero -and $null -ne $b.Win)
    if ($b.Top -ne [IntPtr]::Zero) { [void](Set-TestWindowSize -Window $b.Top -Width 900 -Height 600) }
    Assert "B1 the simulated loss was detected" `
        (Wait-Count $b.Err 'chrome composition device lost \(simulated \(debug test hook\)\); rebuilding' 1 15000)
    Assert "B2 the host was rebuilt with S_OK and counted (rebuilds=1)" `
        (Wait-Count $b.Err "$readyLine rebuilds=1" 1 15000)
    Start-Sleep -Milliseconds 800
    # The seam fires once per host, so a rebuilt host is never lost again.
    $lost = Count-Log $b.Err 'chrome composition device lost'
    $windows = Count-Log $b.Err "$readyLine rebuilds=0"
    Assert "B3 one loss per window, never a rebuild loop ($lost losses, $windows windows)" ($lost -ge 1 -and $lost -le $windows)
    Assert "B4 the app is still running and the pane draws" ((Test-Alive $b) -and (Test-DrawsText $b.Target))
    # B5 (T3309): the rebuild tore the old host down, and the device let go
    # of everything released before it. A teardown that commits only BEFORE
    # its releases leaves the visuals and window-sized surfaces pending, each
    # holding the device, for the life of the process (T2772's measurement).
    $tdAll = Count-Log $b.Err $teardownLine
    $tdLeak = Count-Log $b.Err $teardownLeak
    Assert "B5 the rebuild's teardown left the DComp device with no references ($tdAll teardowns, $tdLeak with refs left)" `
        ($tdAll -ge 1 -and $tdLeak -eq 0)

    # ========================================================================
    "== C: the Direct2D context draws a test fill the target shows"
    # ========================================================================
    Set-Knobs '1' $null '1'
    $c = Start-Arm 'c'
    Assert "C0 the arm's windows came up" ($c.Top -ne [IntPtr]::Zero -and $null -ne $c.Win)
    Assert "C1 the test fill was drawn and attached" (Wait-Count $c.Err 'chrome composition test fill attached: \d+x\d+' 1 15000)
    Assert "C2 no fill step failed" ((Count-Log $c.Err 'test fill failed') -eq 0)
    Assert "C3 the app is still running and the pane draws" ((Test-Alive $c) -and (Test-DrawsText $c.Target))

    # ========================================================================
    "== D: negative control - knob off, nothing is created"
    # ========================================================================
    Set-Knobs $null '1' '1'
    $d = Start-Arm 'd'
    Assert "D0 the arm's windows came up" ($d.Top -ne [IntPtr]::Zero -and $null -ne $d.Win)
    Start-Sleep -Milliseconds 1500
    Assert "D1 no chrome host line at all, even with both seams set" ((Count-Log $d.Err $anyHost) -eq 0)
    Assert "D2 the pane draws" (Test-DrawsText $d.Target)

    # ========================================================================
    "== I: the default (T3954) - no knob at all, every window builds its host"
    # ========================================================================
    Set-Knobs 'unset' $null $null
    Assert "I0 the knob is really unset for this arm" ($null -eq $env:GHOZTTY_COMP_CHROME)
    $i0 = Start-Arm 'i'
    Assert "I1 the arm's windows came up" ($i0.Top -ne [IntPtr]::Zero -and $null -ne $i0.Win)
    Assert "I2 both windows logged the host ready with no knob set ($(Count-Log $i0.Err $readyLine))" `
        (Wait-Count $i0.Err $readyLine 2 15000)
    Assert "I3 the pane draws" (Test-DrawsText $i0.Target)

    # ========================================================================
    "== E: no redirection surface - the window is the visual tree, and works"
    # ========================================================================
    Set-Knobs '1' $null $null '1' '1'
    $e = Start-Arm 'e'
    Assert "E0 the arm's windows came up" ($e.Top -ne [IntPtr]::Zero -and $null -ne $e.Win)
    Assert "E1 both windows were created without one and said so ($(Count-Log $e.Err $noredirLine))" `
        (Wait-Count $e.Err $noredirLine 2 15000)
    Assert "E2 both put the backstop up before the host was ready ($(Count-Log $e.Err $backstopLine))" `
        ((Count-Log $e.Err $backstopLine) -eq 2 -and (Count-Log $e.Err $readyLine) -eq 2)
    Assert "E3 the top-level really carries WS_EX_NOREDIRECTIONBITMAP" `
        ($e.Top -ne [IntPtr]::Zero -and [CcStyle]::NoRedir($e.Top))
    & $Exe +split "--target=$($e.Target)" '--direction=right' '--name=chrome2' 2>$null | Out-Null
    & $Exe +split "--pane=chrome2" '--direction=down' "--view=$PSCommandPath" '--name=chromev' 2>$null | Out-Null
    for ($i = 0; $i -lt 3; $i++) {
        & $Exe +send-keys "--target=chrome2" "echo comp-noredir-t2548-$i" Enter 2>$null | Out-Null
        Start-Sleep -Milliseconds 250
    }
    if ($e.Top -ne [IntPtr]::Zero) {
        [void](Set-TestWindowSize -Window $e.Top -Width 1100 -Height 700)
        Start-Sleep -Milliseconds 500
        [void](Set-TestWindowSize -Window $e.Top -Width 800 -Height 520)
        Start-Sleep -Milliseconds 800
    }
    Assert "E4 the app is still running" (Test-Alive $e)
    Assert "E5 nothing failed, was refused or lost" `
        ((Count-Log $e.Err $unavailLine) -eq 0 -and (Count-Log $e.Err 'backstop failed|no-redirection window refused|device lost') -eq 0)
    $rd = ''
    for ($t = 0; $t -lt 25 -and $rd -notmatch 'comp-noredir-t2548-2'; $t++) {
        $rd = (& $Exe +read '--name=chrome2' 2>$null | Out-String)
        if ($rd -notmatch 'comp-noredir-t2548-2') { Start-Sleep -Milliseconds 200 }
    }
    if ($rd -notmatch 'comp-noredir-t2548-2') { "  +read said: $(($rd.Trim() -split "`n" | Select-Object -Last 4) -join ' | ')" }
    Assert "E6 the panes still answer +read" ($rd -match 'comp-noredir-t2548-2')
    # E7 (T2576): the window that holds the split and the viewer - the
    # sidebar and the viewer's bars are the GDI children it shows.
    $eTop = if ($e.Win) { [IntPtr][int64]$e.Win.id } else { [IntPtr]::Zero }
    if ($eTop -eq [IntPtr]::Zero -or -not [CcStyle]::NoRedir($eTop)) { $eTop = $e.Top }
    Assert-ChildrenLayered 'E7' $eTop $true

    # ========================================================================
    "== J: the default (T4418) - no knob at all, no redirection surface"
    # ========================================================================
    Set-Knobs 'unset' $null $null 'unset' $null
    Assert "J0 every knob is really unset for this arm" `
        ($null -eq $env:GHOZTTY_COMP_CHROME -and $null -eq $env:GHOZTTY_COMP_PRESENT -and $null -eq $env:GHOZTTY_COMP_NOREDIR)
    $j = Start-Arm 'j'
    Assert "J1 the arm's windows came up" ($j.Top -ne [IntPtr]::Zero -and $null -ne $j.Win)
    Assert "J2 both windows were created without one and said so ($(Count-Log $j.Err $noredirLine))" `
        (Wait-Count $j.Err $noredirLine 2 15000)
    Assert "J3 the top-level really carries WS_EX_NOREDIRECTIONBITMAP" `
        ($j.Top -ne [IntPtr]::Zero -and [CcStyle]::NoRedir($j.Top))
    Assert "J4 nothing failed, was refused or lost" `
        ((Count-Log $j.Err $unavailLine) -eq 0 -and (Count-Log $j.Err 'backstop failed|no-redirection window refused|device lost') -eq 0)
    Assert "J5 the pane draws" (Test-DrawsText $j.Target)

    # ========================================================================
    "== K: the opt-out (T4418) - GHOZTTY_COMP_NOREDIR=0 keeps the surface"
    # ========================================================================
    Set-Knobs 'unset' $null $null 'unset' '0'
    $k = Start-Arm 'k'
    Assert "K0 the arm's windows came up" ($k.Top -ne [IntPtr]::Zero -and $null -ne $k.Win)
    Assert "K1 the chrome host is still built" (Wait-Count $k.Err $readyLine 2 15000)
    Assert "K2 no window dropped its redirection surface" `
        ((Count-Log $k.Err $noredirLine) -eq 0 -and -not [CcStyle]::NoRedir($k.Top))
    Assert "K3 the pane draws" (Test-DrawsText $k.Target)

    # ========================================================================
    "== F: the gate - without composition present the window stays redirected"
    # ========================================================================
    Set-Knobs '1' $null $null $null '1'
    $f = Start-Arm 'f'
    Assert "F0 the arm's windows came up" ($f.Top -ne [IntPtr]::Zero -and $null -ne $f.Win)
    Assert "F1 the chrome host is still built" (Wait-Count $f.Err $readyLine 2 15000)
    Assert "F2 no window dropped its redirection surface" `
        ((Count-Log $f.Err $noredirLine) -eq 0 -and (Count-Log $f.Err 'backstop') -eq 0 -and -not [CcStyle]::NoRedir($f.Top))
    Assert "F3 the pane draws" (Test-DrawsText $f.Target)

    # ========================================================================
    "== G: a workspace's viewer made while PARKED is layered when it goes on show (T2576)"
    # ========================================================================
    # Single-window mode: Start-Arm's `+new-window --target=chromeg` parks a
    # workspace behind the one on show. A viewer split into it is made under
    # the park host, where nothing asks for a layer; putting the workspace on
    # show hands it the shared no-redirection window (adoptWindow), and its
    # viewer chrome must be lifted onto a layer there or it composes black.
    Set-Knobs '1' $null $null '1' '1'
    $g = Start-Arm 'g' @('--macos-window-mode=single')
    Assert "G0 the arm's window came up without a redirection surface" `
        ($g.Top -ne [IntPtr]::Zero -and [CcStyle]::NoRedir($g.Top) -and $null -ne $g.Win)
    $ws = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=state')
    $row = @($ws.data.workspaces) | Where-Object { [string]$_.name -eq 'chromeg' } | Select-Object -First 1
    Assert "G1 the second workspace is parked" ($null -ne $row -and $row.parked)
    & $Exe +split '--target=chromeg' '--direction=right' "--view=$PSCommandPath" '--name=chromegv' 2>$null | Out-Null
    # The parked workspace has the viewer once it reports two panes.
    $panes = 0
    for ($t = 0; $t -lt 50 -and $panes -lt 2; $t++) {
        $st = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=state')
        $row = @($st.data.workspaces) | Where-Object { [string]$_.name -eq 'chromeg' } | Select-Object -First 1
        $panes = if ($row) { [int]$row.panes } else { 0 }
        if ($panes -lt 2) { Start-Sleep -Milliseconds 200 }
    }
    Assert "G2 the viewer was made in the parked workspace, not on show ($panes panes)" `
        ($panes -ge 2 -and [CcStyle]::CountClass($g.Top, 'GhozttyViewer') -eq 0)
    $ws = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=show', '--target=chromeg')
    Assert "G3 showing it hands it the shared window" ($ws -and $ws.data.shown -eq $true)
    # The adopted viewer shows once its host is visible under the window.
    for ($t = 0; $t -lt 50 -and [CcStyle]::CountClass($g.Top, 'GhozttyViewer') -lt 1; $t++) { Start-Sleep -Milliseconds 200 }
    Assert-ChildrenLayered 'G4' $g.Top $true
    Assert "G5 the app is still running" (Test-Alive $g)
    # G6 (T3309): since T3191 the workspace switch above surrenders the
    # window, tearing a chrome host down; every such teardown must leave the
    # device with nothing pending.
    $tdAll = 0
    for ($t = 0; $t -lt 25 -and $tdAll -lt 1; $t++) {
        $tdAll = Count-Log $g.Err $teardownLine
        if ($tdAll -lt 1) { Start-Sleep -Milliseconds 200 }
    }
    $tdLeak = Count-Log $g.Err $teardownLeak
    Assert "G6 the workspace switch's teardown left the DComp device with no references ($tdAll teardowns, $tdLeak with refs left)" `
        ($tdAll -ge 1 -and $tdLeak -eq 0)

    # ========================================================================
    "== H: many workspace switches do not pile up GPU memory (T3309)"
    # ========================================================================
    # Every show of the other workspace surrenders the window and tears a
    # chrome host down (T3191). A teardown that left its released visuals
    # pending would keep the desk and caption surfaces (~2.8 MB at this
    # size) each time: 40 teardowns would read 100+ MB. On 2026-11-30 the
    # old commit-before-release order read flat here too (99.8 MB throughout),
    # so this guards the outcome rather than the order.
    $st = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=state')
    $names = @(@($st.data.workspaces) | ForEach-Object { [string]$_.name })
    "  workspaces: $($names -join ', ')"
    $gpid = $g.App.Pid
    function Get-GpuMb($p) {
        $paths = @("\GPU Process Memory(pid_$($p)_*)\Dedicated Usage", "\GPU Process Memory(pid_$($p)_*)\Shared Usage")
        try { $s = (Get-Counter -Counter $paths -ErrorAction Stop).CounterSamples } catch { return -1 }
        return [math]::Round((($s | Measure-Object -Property CookedValue -Sum).Sum) / 1MB, 1)
    }
    $other = $names | Where-Object { $_ -ne 'chromeg' } | Select-Object -First 1
    $before = Get-GpuMb $gpid
    $td0 = Count-Log $g.Err $teardownLine
    for ($i = 0; $i -lt 20; $i++) {
        [void](Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=show', "--target=$other"))
        Start-Sleep -Milliseconds 250
        [void](Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=show', '--target=chromeg'))
        Start-Sleep -Milliseconds 250
        if ($i % 5 -eq 4) { "  after $($i + 1) round trips: gpu=$(Get-GpuMb $gpid) MB teardowns=$((Count-Log $g.Err $teardownLine) - $td0)" }
    }
    # Wait for the last switch's teardown to have logged before sampling.
    for ($t = 0; $t -lt 25 -and ((Count-Log $g.Err $teardownLine) - $td0) -lt 40; $t++) { Start-Sleep -Milliseconds 200 }
    $after = Get-GpuMb $gpid
    $tdN = (Count-Log $g.Err $teardownLine) - $td0
    "  gpu before=$before MB after=$after MB over $tdN teardowns"
    Assert "H1 the switches tore chrome hosts down ($tdN of 40)" ($tdN -ge 30)
    Assert "H2 the process's GPU memory did not pile up (before=$before MB after=$after MB; leak would add 100+)" `
        ($before -ge 0 -and $after -ge 0 -and ($after - $before) -lt 25)
    Assert "H3 every teardown left the device with no references ($(Count-Log $g.Err $teardownLeak) with refs left)" `
        ((Count-Log $g.Err $teardownLeak) -eq 0)
    Assert "H4 the app is still running and the workspace draws" ((Test-Alive $g) -and (Test-DrawsText 'chromeg'))

    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)

    # ========================================================================
    "== L: the flat pane style with no redirection surface shows its caption row (T4427)"
    # ========================================================================
    # The caption buttons' slabs (min, max, close: 3 x 46 DIP at the right
    # edge, the top 24 DIP of the 40 DIP band) in a composed capture: glyph ink
    # over the band reads several colours; a band that never reached the
    # screen reads the backstop's one.
    function Measure-FlatCaption($arm) {
        $flatLine = 'chrome flat desk on the desk visual'
        $hw = if ($arm.Win) { [IntPtr][int64]$arm.Win.id } else { $arm.Top }
        & $Exe +send-keys "--target=$($arm.Target)" "echo comp-flat-t4427" Enter 2>$null | Out-Null
        [void](Wait-Count $arm.Err $flatLine 1 8000)
        $dpi = [int](Get-TestWindowDpi -Window $hw)
        $px = { param([double]$dip) Get-TestChromeDip -Dip $dip -Scale ($dpi / 96.0) }
        $colors = -1
        $s = Get-TestChromePixels -Window $hw -AllowUniform
        if ($s) {
            $right = $s.Left + $s.Width - (& $px 2.0)
            $rect = @(($right - (& $px 138.0)), ($s.Top + (& $px 4.0)), $right, ($s.Top + (& $px 28.0)))
            $colors = Get-TestDistinctColors -Shot $s -Rect $rect -Inset 0 -Step 1
            Close-TestWindowPixels -Shot $s
        }
        return [pscustomobject]@{
            NoRedir = ($hw -ne [IntPtr]::Zero -and [CcStyle]::NoRedir($hw))
            FlatDesk = (Count-Log $arm.Err $flatLine)
            CapVisual = (Count-Log $arm.Err 'chrome caption visual attached')
            Colors = $colors
        }
    }
    Set-Knobs '1' $null $null '1' '1'
    $l = Start-Arm 'l' @('--macos-pane-style=flat')
    $lm = Measure-FlatCaption $l
    "  flat noredir: flatdesk=$($lm.FlatDesk) capvisual=$($lm.CapVisual) caption-button colours=$($lm.Colors)"
    Assert "L0 the flat window really has no redirection surface" $lm.NoRedir
    Assert "L1 the flat desk went on the desk visual, pane headers and all ($($lm.FlatDesk))" ($lm.FlatDesk -ge 1)
    Assert "L2 the caption band went up beside it ($($lm.CapVisual))" ($lm.CapVisual -ge 1)
    Assert "L3 a composed capture reads the caption buttons' ink ($($lm.Colors) colours, want >= 3)" ($lm.Colors -ge 3)
    Assert "L4 the app is still running" (Test-Alive $l)
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)

    "== M: negative control - the pre-T4427 header exclusion leaves the caption row off screen"
    Set-Knobs '1' $null $null '1' '1'
    $env:GHOZTTY_TEST_FLAT_HEADERS_GDI = '1'
    $m = Start-Arm 'm' @('--macos-pane-style=flat')
    $mm = Measure-FlatCaption $m
    Remove-Item env:GHOZTTY_TEST_FLAT_HEADERS_GDI -ErrorAction SilentlyContinue
    "  flat noredir, headers on GDI: flatdesk=$($mm.FlatDesk) capvisual=$($mm.CapVisual) caption-button colours=$($mm.Colors)"
    Assert "M1 the oracle reads the missing caption row as missing (no flat desk, $($mm.Colors) colours, want 0..2)" `
        ($mm.NoRedir -and $mm.FlatDesk -eq 0 -and $mm.Colors -ge 0 -and $mm.Colors -le 2)
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)

    # LAST statement of the top-level try (T1039).
    Complete-TestBody
} finally {
    foreach ($k in $knobs) {
        if ($saved[$k]) { Set-Item "env:$k" $saved[$k] }
        else { Remove-Item "env:$k" -ErrorAction SilentlyContinue }
    }
    $env:LOCALAPPDATA = $savedLocalAppData
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
    Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
}

# --- stamp (T783) ----------------------------------------------------------
if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\..\scripts\guard-due.ps1') `
        update -Guard comp-chrome -Repo (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 2>&1 |
        ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Label 'comp-chrome' -MinPass 30
