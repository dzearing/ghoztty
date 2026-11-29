# T2693 acceptance: a modified Enter reaches a program that asked for it in
# kitty / modifyOtherKeys form, the way it does on macOS.
#
# User report (2026-11-04): Ctrl+Enter does not "send now" in Claude Code on
# Windows; it does on Mac. Claude Code, seeing TERM_PROGRAM=ghostty, turns on
# the kitty keyboard protocol (CSI > 1 u) and modifyOtherKeys 2 (CSI > 4;2 m)
# and then reads VT bytes. Under ConPTY's Win32 Input Mode every key left
# Ghoztty as a key record and conhost flattened Ctrl+Enter to LF (0a) and
# Shift+Enter to CR (0d) - the program could not tell them from Ctrl+J and
# Enter. kitty_key_bridge.zig now sends those keys as the encoder's bytes,
# one char record each, which conhost passes through.
#
# The oracle is a raw-mode Node reader (libuv, the same console read path as
# Claude Code's Bun runtime) that sets its keys up the way Claude Code does
# and prints every byte it receives. It runs on the BACKGROUND test desktop
# (lib\TestDesktop.ps1), so nothing here takes the user's foreground
# (asserted at the end).
#
#   A. kitty on: Ctrl+Enter, Shift+Enter, Alt+Enter and Ctrl+Backspace each
#      arrive as CSI <code>;<mods> u with the right modifier bit.
#   B. Same session, controls: a plain Enter is still CR, Ctrl+J still LF and
#      Ctrl+A still 01 - the bridge only takes the keys a key record cannot
#      carry, and text / Ctrl+letter stay key records.
#   C. kitty off: Ctrl+Enter is LF again - the bridge answers the program's
#      request, it is not a blanket re-encoding.
#   D. modifyOtherKeys 2 alone: Ctrl+Enter arrives as CSI 27;<mods>;13 ~.
#   E. (T2722) every default Claude Code chord, from its own binding list,
#      decodes the way it does from a macOS Ghoztty's bytes - or is a known
#      gap with its own task ($script:KnownChordGaps), and a gap that heals
#      fails until its row is dropped.
#
# Skips (exit 0, SKIP verdict) when node.exe is not on PATH: there is no
# raw-VT reader to read the bytes with.
#
# Only touches ghoztty processes running from this repo's zig-out*.
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-kkbtest$PID"
$errlog = Join-Path $env:TEMP 'ghoztty-kitty-key-bridge-stderr.log'

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneLiveness.ps1')

$script:pass = 0
$script:fail = 0
$script:negReached = $false

function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

$node = Get-Command node.exe -ErrorAction SilentlyContinue
if (-not $node) {
    Write-Host 'SKIP  node.exe is not on PATH: no raw-VT reader to read the bytes with'
    Write-TestVerdict -Pass 0 -Fail 0 -Skipped 1 -Label 'KITTY KEY BRIDGE ACCEPTANCE'
}

# The reader. Mode: kitty (CSI < u, CSI > 1 u), mok (CSI > 4;2 m), none.
# Every chunk is appended to one running hex stream, so a sequence split
# across two reads still reads as one.
$probe = Join-Path $env:TEMP "kitty-key-bridge-probe-$PID.js"
Set-Content -Path $probe -Encoding ASCII -Value @(
    "const mode = process.argv[2] || 'kitty';"
    "process.stdin.setRawMode(true); process.stdin.resume();"
    "if (mode === 'kitty') process.stdout.write('\x1b[<u\x1b[>1u');"
    "if (mode === 'mok') process.stdout.write('\x1b[>4;2m');"
    "console.log('KEYPROBE READY mode=' + mode);"
    "let all = '';"
    "const sink = process.argv[3] || '';"
    "process.stdin.on('data', (b) => { all += Buffer.from(b).toString('hex'); if (sink) require('fs').writeFileSync(sink, all); else console.log('KEYSTREAM ' + all); });"
)

function Stop-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -SettleMs 800) }

# Opens a named window running the reader in $mode, sends $keys (each an
# array of key + modifiers), and returns the hex stream the reader saw.
function Get-KeyStream([string]$mode, [object[]]$keys, [int]$GapMs = 400, [string]$Sink = '', [string]$Tag = '') {
    $name = "kkb$mode$Tag$PID"
    $out = Join-Path $env:TEMP "kitty-key-bridge-$mode-$PID.txt"
    $before = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow' | ForEach-Object { [int64]$_.Hwnd })
    [void](Invoke-LivenessCli $exe "+new-window --target=$name `"--command=node.exe $probe $mode $Sink`"" $out 15)
    $top = [IntPtr]::Zero
    for ($t = 0; $t -lt 50 -and $top -eq [IntPtr]::Zero; $t++) {
        $new = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow' |
            Where-Object { $before -notcontains [int64]$_.Hwnd })
        if ($new.Count -ge 1) { $top = [IntPtr]$new[0].Hwnd } else { Start-Sleep -Milliseconds 100 }
    }
    if ($top -eq [IntPtr]::Zero) { Write-Host "INFO  $mode window never opened"; return $null }
    $panes = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal')
    if ($panes.Count -lt 1) { Write-Host "INFO  $mode window has no pane"; return $null }
    $pane = [IntPtr]$panes[0].Hwnd
    $read = {
        if ((Invoke-LivenessCli $exe "+read --name=$name --lines=200" $out 12) -ne 0) { return '' }
        try { return [string](Get-Content $out -Raw) } catch { return '' }
    }
    $txt = ''
    for ($t = 0; $t -lt 40 -and $txt -notmatch 'KEYPROBE READY'; $t++) {
        $txt = & $read; if ($txt -notmatch 'KEYPROBE READY') { Start-Sleep -Milliseconds 300 }
    }
    if ($txt -notmatch 'KEYPROBE READY') { Write-Host "INFO  $mode reader never started: $(($txt).Trim())"; return $null }
    foreach ($k in $keys) {
        $ok = if ($k[1]) { Send-TestKeys -Window $top -Target $pane -Key $k[0] -Modifiers $k[1] }
              else { Send-TestKeys -Window $top -Target $pane -Key $k[0] }
        if (-not $ok) { Write-Host "INFO  $mode could not deliver $($k -join '+')" }
        Start-Sleep -Milliseconds $GapMs
    }
    # The stream is complete once it stops growing.
    $last = ''; $stream = ''
    for ($t = 0; $t -lt 20; $t++) {
        Start-Sleep -Milliseconds 400
        $txt = & $read
        if ($Sink) {
            # A long stream wraps across screen rows, so the sink file is
            # the only whole copy of it.
            try { $stream = ([string](Get-Content $Sink -Raw -ErrorAction Stop)).Trim() } catch { $stream = '' }
        } else {
            $m = [regex]::Matches($txt, 'KEYSTREAM ([0-9a-f]+)')
            if ($m.Count -gt 0) { $stream = $m[$m.Count - 1].Groups[1].Value }
        }
        if ($stream -and $stream -eq $last) { break }
        $last = $stream
    }
    Write-Host "INFO  $mode stream: $stream"
    Write-Host "INFO  $mode pane: $((($txt -split "`n") | Where-Object { $_.Trim() } | Select-Object -Last 4) -join ' | ')"
    return $stream
}

# Hex of an ASCII string, the way the reader prints bytes.
function Hex([string]$s) { return (-join ([Text.Encoding]::ASCII.GetBytes($s) | ForEach-Object { $_.ToString('x2') })) }

# The modifier field of the first CSI <code> ; <mods> u in the stream, or -1.
function Get-CsiUMods([string]$stream, [int]$code) {
    $text = -join ($(for ($i = 0; $i -lt $stream.Length; $i += 2) { [char][Convert]::ToInt32($stream.Substring($i, 2), 16) }))
    $m = [regex]::Match($text, "\x1b\[$code;(\d+)u")
    if (-not $m.Success) { return -1 }
    return [int]$m.Groups[1].Value
}

function Test-Bit([int]$mods, [int]$bit) { return ($mods -gt 0) -and ((($mods - 1) -band $bit) -ne 0) }

# One chord's bytes, decoded the way a VT key reader does, as a binding name
# ('ctrl+shift+b', 'alt+v', 'up'). Kitty CSI u, CSI 1;N <letter>, CSI N~,
# modifyOtherKeys CSI 27;N;code~, ESC-prefixed alt, C0 controls and plain
# text. '(nothing)' for no bytes, 'raw:<hex>' for anything it cannot read.
function ConvertFrom-KeyText([string]$t) {
    if ($t.Length -eq 0) { return '(nothing)' }
    $modName = {
        param([int]$m)
        if ($m -le 1) { return '' }
        $b = $m - 1; $n = ''
        if ($b -band 4) { $n += 'ctrl+' }
        if ($b -band 2) { $n += 'alt+' }
        if ($b -band 1) { $n += 'shift+' }
        return $n
    }
    $codeName = {
        param([int]$c)
        switch ($c) {
            9 { return 'tab' } 13 { return 'enter' } 27 { return 'escape' }
            32 { return 'space' } 127 { return 'backspace' }
        }
        return [string][char]$c
    }
    $m = [regex]::Match($t, '^\x1b\[(\d+)(?:;(\d+))?u$')
    if ($m.Success) {
        $mods = if ($m.Groups[2].Success) { [int]$m.Groups[2].Value } else { 1 }
        return (& $modName $mods) + (& $codeName ([int]$m.Groups[1].Value))
    }
    $m = [regex]::Match($t, '^\x1b\[27;(\d+);(\d+)~$')
    if ($m.Success) { return (& $modName ([int]$m.Groups[1].Value)) + (& $codeName ([int]$m.Groups[2].Value)) }
    $m = [regex]::Match($t, '^\x1b\[(?:1;(\d+))?([ABCDHF])$')
    if ($m.Success) {
        $mods = if ($m.Groups[1].Success) { [int]$m.Groups[1].Value } else { 1 }
        $k = @{ A = 'up'; B = 'down'; C = 'right'; D = 'left'; H = 'home'; F = 'end' }[$m.Groups[2].Value]
        return (& $modName $mods) + $k
    }
    $m = [regex]::Match($t, '^\x1b\[(\d+)(?:;(\d+))?~$')
    if ($m.Success) {
        $mods = if ($m.Groups[2].Success) { [int]$m.Groups[2].Value } else { 1 }
        $k = @{ 2 = 'insert'; 3 = 'delete'; 5 = 'pageup'; 6 = 'pagedown' }[[int]$m.Groups[1].Value]
        if ($k) { return (& $modName $mods) + $k }
    }
    if ($t -eq "$([char]27)[Z") { return 'shift+tab' }
    if ($t.Length -eq 1) {
        $c = [int][char]$t
        switch ($c) {
            0x0d { return 'enter' } 0x09 { return 'tab' } 0x1b { return 'escape' }
            0x7f { return 'backspace' } 0x08 { return 'backspace' } 0x20 { return 'space' }
            0x00 { return 'ctrl+space' } 0x1d { return 'ctrl+]' } 0x1f { return 'ctrl+_' }
        }
        if ($c -ge 1 -and $c -le 26) { return 'ctrl+' + [char]($c + 96) }
        if ($c -ge 65 -and $c -le 90) { return 'shift+' + [char]($c + 32) }
        if ($c -ge 33 -and $c -le 126) { return [string][char]$c }
    }
    if ($t.Length -eq 2 -and $t[0] -eq [char]27) {
        $inner = ConvertFrom-KeyText ([string]$t[1])
        if ($inner -notmatch '^raw:') { return 'alt+' + $inner }
    }
    return 'raw:' + (Hex $t)
}

# Section E's chords that a Windows ConPTY delivers differently from macOS
# today, each owned by an open task (keys are section E's labels).
$script:KnownChordGaps = @{
    # Ghoztty's Windows plain-Ctrl app shortcuts take them first (D111).
    'ctrl+T' = 'T3912 new_tab'; 'ctrl+K' = 'T3912 clear_screen'
    'ctrl+P' = 'T3912 command palette'; 'ctrl+N' = 'T3912 new_window'
    'ctrl+D' = 'T3912 new_split'; 'ctrl+shift+B' = 'T3912 banner prompt'
    'ctrl+minus' = 'T3912 font size'; 'ctrl+plus' = 'T3912 font size'
    'ctrl+Home' = 'T3912 scroll'; 'ctrl+End' = 'T3912 scroll'
    'shift+Home' = 'T3912 scroll'; 'shift+End' = 'T3912 scroll'
    # The kitty bridge does not carry a modified Space.
    'shift+Space' = 'T3913 flattened to a plain space'
}

Stop-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$launched = @()
$app = $null

try {
    if ($NegativeControl) {
        Write-Host 'NEGATIVE CONTROL: section A expects Ctrl+Enter WITHOUT its ctrl bit - this run MUST fail'
    }
    Remove-Item $errlog -ErrorAction SilentlyContinue
    $app = Start-OnTestDesktop -Exe $exe -Arguments @('--session-persistence=false') -StdErr $errlog
    Start-Sleep -Seconds 3
    if ($app.Process -and $app.Process.HasExited) { Write-Host 'SETUP FAIL: GUI died at launch'; exit 1 }
    $launched += $script:GhozttyTestDesktopPids
    $top0 = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top0 -eq [IntPtr]::Zero) { Write-Host 'SETUP FAIL: top window not found'; exit 1 }
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'window is NOT enumerable on the interactive desktop'

    # -----------------------------------------------------------------------
    # A + B. kitty on.
    # -----------------------------------------------------------------------
    $s = Get-KeyStream 'kitty' @(
        @('Enter', 'ctrl'), @('Enter', 'shift'), @('Enter', 'alt'), @('Backspace', 'ctrl'),
        @('Enter', ''), @('J', 'ctrl'), @('A', 'ctrl'))
    Assert ($null -ne $s) 'A: setup: the kitty reader read keys'
    if ($null -ne $s) {
        # The 13;N u forms in send order: ctrl, shift, alt.
        $text = -join ($(for ($i = 0; $i -lt $s.Length; $i += 2) { [char][Convert]::ToInt32($s.Substring($i, 2), 16) }))
        $enters = @([regex]::Matches($text, "\x1b\[13;(\d+)u") | ForEach-Object { [int]$_.Groups[1].Value })
        Assert ($enters.Count -eq 3) "A: three modified Enters arrived as CSI 13;N u (saw $($enters.Count))"
        $ctrlOk = ($enters.Count -ge 1) -and (Test-Bit $enters[0] 4)
        $ctrlLabel = "A: Ctrl+Enter carries the ctrl bit (mods=$(if ($enters.Count -ge 1) { $enters[0] } else { 'none' }))"
        if ($NegativeControl) { $ctrlOk = -not $ctrlOk; $ctrlLabel += ' [NEGATED]'; $script:negReached = $true }
        Assert $ctrlOk $ctrlLabel
        Assert (($enters.Count -ge 2) -and (Test-Bit $enters[1] 1) -and -not (Test-Bit $enters[1] 4)) 'A: Shift+Enter carries shift and not ctrl'
        Assert (($enters.Count -ge 3) -and (Test-Bit $enters[2] 2)) 'A: Alt+Enter carries alt'
        Assert (Test-Bit (Get-CsiUMods $s 127) 4) 'A: Ctrl+Backspace arrived as CSI 127;N u with ctrl'
        # B. After the CSI-u run: CR (plain Enter), LF (Ctrl+J), 01 (Ctrl+A).
        Assert ($s.EndsWith('0d0a01')) "B: plain Enter, Ctrl+J and Ctrl+A still arrive as 0d 0a 01 (tail $($s.Substring([math]::Max(0, $s.Length - 12))))"
        # Before that tail, no bare LF or CR: no modified Enter fell back to
        # its flattened byte.
        $head = $text.Substring(0, [math]::Max(0, $text.Length - 3))
        Assert (-not ($head.Contains([string][char]0x0a) -or $head.Contains([string][char]0x0d))) 'B: no modified Enter leaked out as a bare LF or CR'
    }

    # -----------------------------------------------------------------------
    # D. modifyOtherKeys 2 alone.
    # -----------------------------------------------------------------------
    $s = Get-KeyStream 'mok' @(,@('Enter', 'ctrl'))  # unary comma: a lone inner array would unroll into two strings
    Assert ($null -ne $s) 'D: setup: the modifyOtherKeys reader read keys'
    if ($null -ne $s) {
        $text = -join ($(for ($i = 0; $i -lt $s.Length; $i += 2) { [char][Convert]::ToInt32($s.Substring($i, 2), 16) }))
        $m = [regex]::Match($text, "\x1b\[27;(\d+);13~")
        Assert ($m.Success -and (Test-Bit ([int]$m.Groups[1].Value) 4)) "D: Ctrl+Enter arrived as CSI 27;N;13~ with ctrl (saw $s)"
    }

    # -----------------------------------------------------------------------
    # C. kitty off: the old bytes.
    # -----------------------------------------------------------------------
    $s = Get-KeyStream 'none' @(@('Enter', 'ctrl'), @('Enter', 'shift'))
    Assert ($null -ne $s) 'C: setup: the plain reader read keys'
    if ($null -ne $s) {
        Assert ($s -eq '0a0d') "C: with nothing asked for, Ctrl+Enter / Shift+Enter stay LF / CR (saw $s)"
    }

    # -----------------------------------------------------------------------
    # E. Every default Claude Code chord (T2722), kitty on.
    #
    # The table is Claude Code's own default binding list (keybindings-help
    # skill, 2026-11-28), one row per distinct chord; a two-key chord such as
    # ctrl+x ctrl+e is covered by its two keys. Each row carries the bytes a
    # macOS Ghoztty writes for it under kitty flags 1 and the names Claude
    # Code binds to the same action - so Ctrl+A as C0 01 and Alt+V as ESC v
    # both pass, the way Claude Code reads them. A plain 'z' goes between
    # chords, so the stream splits into one chunk per chord. cmd+k / cmd+c
    # (no Windows key reaches a terminal) and ctrl+shift+c (the terminal's
    # own copy on both platforms) are left out.
    # -----------------------------------------------------------------------
    $E = [string][char]27
    $chords = @(
        # key, modifiers, macOS bytes, accepted decodings
        @('T', 'ctrl', "$E[116;5u", 'ctrl+t'),
        @('O', 'ctrl', "$E[111;5u", 'ctrl+o'),
        @('B', 'ctrl,shift', "$E[98;6u", 'ctrl+shift+b'),
        @('Up', 'ctrl', "$E[1;5A", 'ctrl+up'),
        @('Down', 'ctrl', "$E[1;5B", 'ctrl+down'),
        @('Up', 'alt', "$E[1;3A", 'alt+up'),
        @('Down', 'alt', "$E[1;3B", 'alt+down'),
        @('rbracket', 'ctrl', "$E[93;5u", 'ctrl+]'),
        @('R', 'ctrl', "$E[114;5u", 'ctrl+r'),
        @('Up', '', "$E[A", 'up'),
        @('Down', '', "$E[B", 'down'),
        @('Escape', '', "$E[27u", 'escape'),
        @('Tab', 'shift', "$E[9;2u", 'shift+tab'),
        @('P', 'alt', "$E[112;3u", 'alt+p'),
        @('Up', 'shift', "$E[1;2A", 'shift+up'),
        @('Down', 'shift', "$E[1;2B", 'shift+down'),
        @('O', 'alt', "$E[111;3u", 'alt+o'),
        @('Y', 'ctrl', "$E[121;5u", 'ctrl+y'),
        @('T', 'alt', "$E[116;3u", 'alt+t'),
        @('W', 'alt', "$E[119;3u", 'alt+w'),
        @('Enter', '', "`r", 'enter'),
        @('Enter', 'ctrl', "$E[13;5u", 'ctrl+enter'),
        @('J', 'ctrl', "$E[106;5u", 'ctrl+j'),
        @('minus', 'ctrl', "$E[45;5u", 'ctrl+-|ctrl+_|ctrl+shift+-|ctrl+shift+_'),
        @('minus', 'ctrl,shift', "$E[45;6u", 'ctrl+-|ctrl+_|ctrl+shift+-|ctrl+shift+_'),
        @('plus', 'ctrl', "$E[61;5u", 'ctrl+='),
        @('G', 'ctrl', "$E[103;5u", 'ctrl+g'),
        @('S', 'ctrl', "$E[115;5u", 'ctrl+s'),
        @('V', 'alt', "$E[118;3u", 'alt+v'),
        @('L', 'ctrl', "$E[108;5u", 'ctrl+l'),
        @('X', 'ctrl', "$E[120;5u", 'ctrl+x'),
        @('E', 'ctrl', "$E[101;5u", 'ctrl+e'),
        @('K', 'ctrl', "$E[107;5u", 'ctrl+k'),
        @('B', 'ctrl', "$E[98;5u", 'ctrl+b'),
        @('A', 'ctrl', "$E[97;5u", 'ctrl+a'),
        @('P', 'ctrl', "$E[112;5u", 'ctrl+p'),
        @('N', 'ctrl', "$E[110;5u", 'ctrl+n'),
        @('U', 'ctrl', "$E[117;5u", 'ctrl+u'),
        @('F', 'ctrl', "$E[102;5u", 'ctrl+f'),
        @('Tab', '', "`t", 'tab'),
        @('Space', '', ' ', 'space'),
        @('Space', 'shift', "$E[32;2u", 'shift+space'),
        @('Backspace', '', [string][char]0x7f, 'backspace'),
        @('Delete', '', "$E[3~", 'delete'),
        @('Left', '', "$E[D", 'left'),
        @('Right', '', "$E[C", 'right'),
        @('PageUp', '', "$E[5~", 'pageup'),
        @('PageDown', '', "$E[6~", 'pagedown'),
        @('Home', '', "$E[H", 'home'),
        @('End', '', "$E[F", 'end'),
        @('Home', 'ctrl', "$E[1;5H", 'ctrl+home'),
        @('End', 'ctrl', "$E[1;5F", 'ctrl+end'),
        @('Left', 'shift', "$E[1;2D", 'shift+left'),
        @('Right', 'shift', "$E[1;2C", 'shift+right'),
        @('Home', 'shift', "$E[1;2H", 'shift+home'),
        @('End', 'shift', "$E[1;2F", 'shift+end'),
        @('G', 'shift', 'G', 'shift+g'),
        @('Q', '', 'q', 'q'),
        @('D', 'ctrl', "$E[100;5u", 'ctrl+d'),
        # Last: if it ever became a console ctrl event it would end the
        # reader, and nothing after it could be read.
        @('C', 'ctrl', "$E[99;5u", 'ctrl+c')
    )
    $keys = New-Object System.Collections.ArrayList
    foreach ($c in $chords) {
        $mods = if ($c[1]) { [string[]]@($c[1] -split ',') } else { $null }
        [void]$keys.Add(@($c[0], $mods))
        [void]$keys.Add(@('Z', $null))
    }
    $sink = Join-Path $env:TEMP "kitty-key-bridge-table-$PID.hex"
    Remove-Item $sink -ErrorAction SilentlyContinue
    $s = Get-KeyStream 'kitty' $keys.ToArray() 120 $sink 'table'
    Remove-Item $sink -ErrorAction SilentlyContinue
    Assert ($null -ne $s) 'E: setup: the kitty reader read the chord table'
    if ($null -ne $s) {
        $text = -join ($(for ($i = 0; $i -lt $s.Length; $i += 2) { [char][Convert]::ToInt32($s.Substring($i, 2), 16) }))
        # The separator closes every chunk, so only the empty tail is dropped.
        $chunks = @($text -csplit 'z')
        if ($chunks.Count -gt 0) { $chunks = @($chunks | Select-Object -First ($chunks.Count - 1)) }
        Assert ($chunks.Count -eq $chords.Count) "E: one chunk per chord ($($chunks.Count) of $($chords.Count); a lost separator breaks the split)"
        $selfBad = @(); $winOk = 0; $mismatch = @()
        for ($i = 0; $i -lt $chords.Count; $i++) {
            $c = $chords[$i]
            $accept = @($c[3] -split '\|')
            $label = if ($c[1]) { (@($c[1] -split ',') + $c[0]) -join '+' } else { $c[0] }
            $mac = ConvertFrom-KeyText $c[2]
            if ($accept -notcontains $mac) { $selfBad += "$label=>$mac" }
            $got = if ($i -lt $chunks.Count) { [string]$chunks[$i] } else { $null }
            $win = if ($null -eq $got) { '(missing)' } else { ConvertFrom-KeyText $got }
            $hex = if ($null -eq $got) { '' } else { Hex $got }
            if ($accept -contains $win) { $winOk++; Write-Host "INFO  E: $label -> $win ($hex)" }
            else {
                $mismatch += $label
                Write-Host "INFO  E: MISMATCH $label -> $win ($hex); macOS sends $(Hex $c[2]) = $mac" -ForegroundColor Yellow
            }
        }
        Assert ($selfBad.Count -eq 0) "E: the table's own macOS bytes decode to their binding (bad: $($selfBad -join ', '))"
        $unfiled = @($mismatch | Where-Object { -not $script:KnownChordGaps.ContainsKey($_) })
        $healed = @($script:KnownChordGaps.Keys | Where-Object { $mismatch -notcontains $_ })
        foreach ($m in $mismatch) { if ($script:KnownChordGaps.ContainsKey($m)) { Write-Host "INFO  E: $m is a known gap ($($script:KnownChordGaps[$m]))" } }
        Assert ($unfiled.Count -eq 0) "E: every chord decodes as on macOS or has a filed task ($winOk of $($chords.Count) match; unfiled: $($unfiled -join ', '))"
        Assert ($healed.Count -eq 0) "E: no known gap has quietly healed (now matching: $($healed -join ', ') - close its task and drop the row)"
    }

    Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash'
} catch {
    Write-Host "ERROR $_" -ForegroundColor Red
    $script:fail++
} finally {
    if ($app) { Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue }
    Remove-TestDesktop
    Stop-RepoInstances
    Remove-Item $probe -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @($launched | Select-Object -Unique)
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"
}

if ($NegativeControl -and -not $script:negReached) {
    Assert $false 'NEGATIVE CONTROL never reached its inverted assertion'
}

Complete-TestBody
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard kitty-key-bridge -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'KITTY KEY BRIDGE ACCEPTANCE'
