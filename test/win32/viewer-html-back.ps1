# T4674 acceptance: Back from an in-pane website returns to the local HTML page
# it came from, with the page's own read access - and nobody else's.
#
# A local .html page moves ITSELF to a loopback website in the same pane (a
# script navigation; a user's cross-site click leaves the pane instead, T825).
# The pane then drops its read grant, which is right: a website must not read
# the user's disk. Back has to bring the grant back with the page.
#
#   A  Back (twice) and Forward: title, address, DOM, stylesheet, image, and the
#      pane's own location in +list, with no extra history entry.
#   B  a save of the returned file reloads it in place.
#   C  a page one directory down comes back under the ORIGINAL root, so its
#      `../app.css` still loads (a re-derived root would be `docs\`).
#   D  the website reads nothing: its script, image and fetch of the page host
#      are refused, and sending the pane to a local file that was never on
#      screen is refused too - also when reached again by Back or Forward.
#   E  another file in another folder opened in between: Back restores the
#      FIRST file's grant, not the one in force a moment ago.
#
# ORACLES: the page through CDP (real DOM, computed style, naturalWidth), the
# native Back / Forward buttons clicked by a posted mouse event, +list over IPC,
# and the pane's own `served=` log lines for what left the disk.
#
#   powershell -NoProfile -File test\win32\viewer-html-back.ps1
param()

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\FreePort.ps1')
. (Join-Path $PSScriptRoot 'lib\WebViewCdp.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')
[void](Assert-GhozttyIsolatedBuild -Exe $exe)
Set-GhozttyTestIsolation -Tag 't4674' | Out-Null
$cdpPort = Enable-WebViewCdp
$script:pass = 0; $script:fail = 0
function Assert([bool]$ok, [string]$label) {
    if ($ok) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Request([string]$action, [string[]]$options) {
    $reply = Invoke-GhozttyIpc -Action $action -Arguments $options
    if (-not $reply -or -not $reply.success) { throw "IPC $action failed: $($reply.error)" }
    return $reply
}
function Eval([string]$js) { return Invoke-CdpEval -Conn $script:conn -Expression $js }
function Wait-Page([string]$js, [int]$seconds = 6) {
    $end = (Get-Date).AddSeconds($seconds)
    do { try { if ((Eval $js) -eq $true) { return $true } } catch { }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $end)
    return $false
}
function Click-Nav([int]$slot) {
    # Back is slot 0, forward slot 1: a posted click on the real nav strip.
    $viewer = @(Get-TestChildWindows -Window $script:top -Class 'GhozttyViewer' | Where-Object { $_.Visible -and $_.Width -gt 0 }) | Select-Object -First 1
    if (-not $viewer) { throw 'visible GhozttyViewer child not found' }
    $bar = @(Get-TestChildWindows -Window ([IntPtr][int64]$viewer.Hwnd) -Class 'GhozttyViewerNav' | Where-Object { $_.Width -gt 0 }) | Select-Object -First 1
    if (-not $bar) { throw 'native GhozttyViewerNav child not found' }
    $r = Get-TestWindowRect -Window ([IntPtr][int64]$bar.Hwnd)
    $scale = $r.Height / 36.0
    $x = $r.Left + (Get-TestChromeDip -Dip (4 + 14 + 32 * $slot) -Scale $scale)
    $y = $r.Top + [int]($r.Height / 2)
    if (-not (Send-TestMouse -Window $script:top -Target ([IntPtr][int64]$bar.Hwnd) -X $x -Y $y -Action click)) { throw "nav slot $slot click not delivered" }
}
function Get-Leaves($node) {
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    return @(Get-Leaves $node.left) + @(Get-Leaves $node.right)
}
function Get-ViewerPane {
    $d = (Request 'list' @('--json')).data
    foreach ($w in $d.windows) { foreach ($t in $w.tabs) { foreach ($l in @(Get-Leaves $t.splits)) {
        if ($l.type -eq 'viewer') { return $l }
    } } }
    return $null
}
function Wait-Location([string]$want, [int]$seconds = 5) {
    $end = (Get-Date).AddSeconds($seconds)
    do {
        $script:lastUrl = [string](Get-ViewerPane).url
        if ($script:lastUrl -eq $want) { return $true }
        Start-Sleep -Milliseconds 150
    } while ((Get-Date) -lt $end)
    return $false
}
# What the page host has served so far, as relative paths.
function Get-Served {
    $fs = [IO.File]::Open($errlog, 'Open', 'Read', 'ReadWrite')
    try { $text = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
    return @([regex]::Matches($text, 'viewer page pane=\S+ served=(\S+)') | ForEach-Object { $_.Groups[1].Value })
}
function Get-HistoryState {
    $h = Invoke-Cdp $script:conn 'Page.getNavigationHistory'
    return [pscustomobject]@{ Index = [int]$h.currentIndex; Count = @($h.entries).Count }
}
# A page the user never touched is one Chromium's Back SKIPS, so click it first
# (a trusted CDP click), as a reader would have. Then wait the gesture out: a
# cross-site move inside it is the user's click and leaves the pane (T825).
# Then the page moves itself, as a redirecting page does.
function Move-Page([string]$url) {
    foreach ($type in @('mousePressed', 'mouseReleased')) {
        [void](Invoke-Cdp $script:conn 'Input.dispatchMouseEvent' @{ type = $type; x = 40.0; y = 40.0; button = 'left'; clickCount = 1 })
    }
    Assert (Wait-Page 'navigator.userActivation.hasBeenActive && !navigator.userActivation.isActive' 8) "...clicked, then idle, before moving to $url"
    [void](Eval "setTimeout(() => { location.href = '$url'; }, 0); 0")
}
# Open a location the way the user does: the address field, then Enter.
function Enter-Address([string]$where) {
    $viewer = @(Get-TestChildWindows -Window $script:top -Class 'GhozttyViewer' | Where-Object { $_.Visible -and $_.Width -gt 0 }) | Select-Object -First 1
    $bar = @(Get-TestChildWindows -Window ([IntPtr][int64]$viewer.Hwnd) -Class 'GhozttyViewerNav') | Select-Object -First 1
    $edit = @(Get-TestChildWindows -Window ([IntPtr][int64]$bar.Hwnd) -Class 'Edit') | Select-Object -First 1
    if (-not $edit) { throw 'the address field was not found' }
    $h = [IntPtr][int64]$edit.Hwnd
    if (-not (Send-TestMouse -Window $script:top -Target ([IntPtr][int64]$bar.Hwnd) -X ($bar.Left + [int]($bar.Width / 2)) -Y ($bar.Top + [int]($bar.Height / 2)) -Action click)) { throw 'address click not delivered' }
    $end = (Get-Date).AddSeconds(4)
    while ([int64](Get-TestFocusedWindow -Window $script:top) -ne [int64]$h -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 50 }
    [void](Send-TestControlText -Control $h -Text $where)
    $end = (Get-Date).AddSeconds(4)
    while ((Get-TestControlText -Control $h) -ne $where -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 50 }
    Assert ((Get-TestControlText -Control $h) -eq $where) "the address field holds '$where'"
    [void](Send-TestKeys -Window $script:top -Target $h -Key Enter)
}
$localReady = "document.readyState === 'complete' && !!document.getElementById('T4674_LOCAL')"
$siteReady = "document.readyState === 'complete' && !!document.getElementById('T4674_SITE')"
function Probe-Local([string]$label, [string]$path, [string]$title) {
    $dom = Wait-Page "$localReady && document.title === '$title'"
    $state = [string](Eval 'JSON.stringify({url:location.href,title:document.title,bg:document.body?getComputedStyle(document.body).backgroundColor:null,img:document.images.length?document.images[0].naturalWidth:-1})')
    Write-Host "EVIDENCE $label $state"
    Assert $dom "$label the local page is on screen ('$title')"
    Assert ($state -match 'rgb\(0, 221, 238\)') "$label its stylesheet applies"
    Assert ($state -match '"img":7') "$label its image loads"
    Assert (Wait-Location $path) "$label +list names the file (got '$script:lastUrl')"
}

Add-Type -AssemblyName System.Drawing
$work = Join-Path $repo "temp\scratch\T4674-$PID-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
$site = Join-Path $work 'site'; $other = Join-Path $work 'other'
foreach ($d in @($site, (Join-Path $site 'docs'), $other)) { [void](New-Item -ItemType Directory -Force -Path $d) }
function New-Local([string]$title, [string]$up) {
    return "<!doctype html><html><head><meta charset=`"utf-8`"><title>$title</title><link rel=`"stylesheet`" href=`"${up}app.css`"></head><body><h1 id=`"T4674_LOCAL`">$title</h1><img src=`"${up}dot.png`"></body></html>"
}
$index = Join-Path $site 'index.html'; $two = Join-Path $site 'docs\two.html'; $otherPage = Join-Path $other 'other.html'
[IO.File]::WriteAllText($index, (New-Local 'T4674 index' ''))
[IO.File]::WriteAllText($two, (New-Local 'T4674 two' '../'))
[IO.File]::WriteAllText((Join-Path $site 'secret.html'), (New-Local 'T4674 secret' ''))
[IO.File]::WriteAllText((Join-Path $site 'secret.js'), 'window.T4674_LEAK = true;')
[IO.File]::WriteAllText($otherPage, (New-Local 'T4674 other' ''))
foreach ($d in @($site, $other)) {
    [IO.File]::WriteAllText((Join-Path $d 'app.css'), 'body{background:#00ddee}')
    $bmp = New-Object System.Drawing.Bitmap(7, 5)
    try { $bmp.Save((Join-Path $d 'dot.png'), [System.Drawing.Imaging.ImageFormat]::Png) } finally { $bmp.Dispose() }
}
# The website tries every cheap way to read the local page's folder.
$siteHtml = @'
<!doctype html><html><head><title>T4674 site</title></head><body><h1 id="T4674_SITE">site</h1>
<script>
window.T4674_TRIED = 0;
const done = () => { window.T4674_TRIED++; };
const s = document.createElement('script'); s.src = 'https://ghoztty-page/secret.js'; s.onload = s.onerror = done; document.head.append(s);
const i = new Image(); i.onload = () => { window.T4674_IMG = i.naturalWidth; done(); }; i.onerror = done; i.src = 'https://ghoztty-page/dot.png?site';
fetch('https://ghoztty-page/index.html', {mode: 'no-cors'}).then(done, done);
</script></body></html>
'@
$port = Resolve-TestPort -Name 't4674-http'
$server = Start-Job -ArgumentList $port, $siteHtml -ScriptBlock {
    param($p, $html)
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://127.0.0.1:$p/"); $listener.Start()
    'ready'
    $body = [Text.Encoding]::UTF8.GetBytes($html)
    try { while ($listener.IsListening) {
        $pending = $listener.GetContextAsync()
        while (-not $pending.Wait(250)) { }
        $ctx = $pending.Result
        $ctx.Response.ContentType = 'text/html; charset=utf-8'
        $ctx.Response.Headers.Add('Cache-Control', 'no-store')
        $ctx.Response.ContentLength64 = $body.Length
        $ctx.Response.OutputStream.Write($body, 0, $body.Length); $ctx.Response.Close()
    } } finally { $listener.Stop(); $listener.Close() }
}
$siteUrl = "http://127.0.0.1:$port/site.html"
$errlog = Join-Path $work 'app-stderr.log'
Start-TestForegroundWatch
$td = New-TestDesktop
# A private browser profile: a WebView2 process that is already running keeps
# its own CDP port.
$previousLocalAppData = $env:LOCALAPPDATA
$env:LOCALAPPDATA = Join-Path $work 'localappdata'
[void](New-Item -ItemType Directory -Force -Path $env:LOCALAPPDATA)
$script:conn = $null
try {
    $end = (Get-Date).AddSeconds(10)
    do { $signal = Receive-Job $server -ErrorAction Stop
        if ($signal -eq 'ready') { break }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $end)
    if ($signal -ne 'ready') { throw 'loopback fixture did not start' }
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @('--config-default-files=false', '--session-persistence=false', '--initial-window=false')
    [void](Request 'new-window' @('--target=t4674', "--view=$index"))
    $script:top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($script:top -eq [IntPtr]::Zero) { throw 'test desktop has no GhozttyWindow' }
    $end = (Get-Date).AddSeconds(15)
    do {
        foreach ($target in @(Get-CdpTargets -Port $cdpPort)) {
            $candidate = $null
            try { $candidate = Connect-Cdp -WebSocketUrl $target.webSocketDebuggerUrl
                if ((Invoke-CdpEval $candidate $localReady) -eq $true) { $script:conn = $candidate; break }
            } catch { }
            Close-Cdp $candidate
        }
        if (-not $script:conn) { Start-Sleep -Milliseconds 200 }
    } while (-not $script:conn -and (Get-Date) -lt $end)
    if (-not $script:conn) { throw 'no CDP target with the local page' }

    # --- A. Back, Forward, Back ----------------------------------------------
    Probe-Local 'A initial' $index 'T4674 index'
    $base = Get-HistoryState
    Move-Page $siteUrl
    Assert (Wait-Page $siteReady) 'A the local page moved itself to the website, in this pane'
    Assert (Wait-Location $siteUrl) "A +list names the website (got '$script:lastUrl')"
    for ($cycle = 1; $cycle -le 2; $cycle++) {
        Click-Nav 0
        Probe-Local "A back $cycle" $index 'T4674 index'
        $h = Get-HistoryState
        Assert ($h.Index -eq $base.Index -and $h.Count -eq $base.Count + 1) "A back $cycle adds no history entry (index $($h.Index), $($h.Count) entries)"
        if ($cycle -eq 1) {
            Click-Nav 1
            Assert (Wait-Page $siteReady) 'A forward returns to the website'
            Assert (Wait-Location $siteUrl) "A forward: +list names the website (got '$script:lastUrl')"
        }
    }

    # --- B. the returned file is watched again -------------------------------
    $before = Get-HistoryState
    [IO.File]::WriteAllText($index, (New-Local 'T4674 index saved' ''))
    Assert (Wait-Page "document.title === 'T4674 index saved'") 'B saving the returned file refreshes it'
    $after = Get-HistoryState
    Assert ($after.Index -eq $before.Index -and $after.Count -eq $before.Count) 'B ...in place, with history unchanged'

    # --- C. the root is the one the pane was given ---------------------------
    Move-Page 'https://ghoztty-page/docs/two.html#part two'
    Probe-Local 'C subpage' $two 'T4674 two'
    Move-Page $siteUrl
    Assert (Wait-Page $siteReady) 'C the subpage moved itself to the website'
    Click-Nav 0
    Probe-Local 'C back to the subpage' $two 'T4674 two'
    Click-Nav 0
    Probe-Local 'C back to the index' $index 'T4674 index saved'

    # --- D. a website gets nothing -------------------------------------------
    Move-Page $siteUrl
    Assert (Wait-Page "$siteReady && window.T4674_TRIED === 3") 'D the website made its three local requests'
    Assert ((Eval '!window.T4674_LEAK && !window.T4674_IMG') -eq $true) 'D ...and got no script and no image'
    $quiet = @(Get-Served).Count
    Move-Page 'https://ghoztty-page/secret.html'
    Assert (Wait-Page "location.protocol === 'chrome-error:'") 'D a website sent to a local address gets the browser''s refusal'
    Assert (-not (Wait-Page $localReady 1)) 'D a website cannot open a local file that was never on screen'
    Click-Nav 0
    Assert (Wait-Page $siteReady) 'D back returns to the website'
    Click-Nav 1
    Assert (Wait-Page "location.protocol === 'chrome-error:'") 'D forward onto it gets the refusal again'
    Assert (-not (Wait-Page $localReady 1)) 'D ...and Forward onto the refused address is still refused'
    $now = @(Get-Served)
    Assert ($now.Count -eq $quiet) "D nothing was read from disk for any of it ($quiet -> $($now.Count))"
    Assert (@($now | Where-Object { $_ -like 'secret*' }).Count -eq 0) 'D secret.html and secret.js were never served'
    Click-Nav 0
    Assert (Wait-Page $siteReady) 'D back on the website'
    Click-Nav 0
    Probe-Local 'D back from it all' $index 'T4674 index saved'

    # --- E. another folder's page in between ---------------------------------
    Enter-Address $otherPage
    Probe-Local 'E other folder' $otherPage 'T4674 other'
    Click-Nav 0
    Probe-Local 'E back to the first folder' $index 'T4674 index saved'
    Assert (Select-String -Path $errlog -SimpleMatch "returned to page=https://ghoztty-page/index.html root=$site" -Quiet) 'E ...under the first folder, by the pane''s own account'

    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'app never appeared on the user desktop'
    Complete-TestBody
} catch {
    $script:fail++
    Write-Host "FAIL  harness setup or navigation: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Close-Cdp $script:conn
    Stop-Job $server -ErrorAction SilentlyContinue
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
    Disable-WebViewCdp
    $env:LOCALAPPDATA = $previousLocalAppData
}
$foreground = @(Stop-TestForegroundWatch)
Assert (@(Get-TestLaunchedPids | Where-Object { $foreground -contains $_ }).Count -eq 0) 'no test app took user desktop foreground'
if ($script:fail -eq 0 -and (Test-TestBodyComplete)) {
    & powershell -NoProfile -File (Join-Path $repo 'scripts\guard-due.ps1') update -Guard viewer-html-back -Repo $repo
    if ($LASTEXITCODE -ne 0) { $script:fail++ }
}
Write-TestVerdict -Label 'viewer-html-back' -Pass $script:pass -Fail $script:fail
