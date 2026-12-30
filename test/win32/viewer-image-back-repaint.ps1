# The background desktop cannot give a trustworthy WebView or DWM pixel
# capture. This harness checks renderer DOM/layout and genuine input/history;
# a visible-screen check remains a D104 night-only acceptance step.
param([switch]$NegativeControl)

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
Set-GhozttyTestIsolation -Tag 't4672' | Out-Null
$cdpPort = Enable-WebViewCdp
$script:pass = 0; $script:fail = 0
function Assert([bool]$ok, [string]$label) {
    if ($ok) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" }
}
# A direct request can never auto-launch another app on the input desktop.
function Request([string]$action, [string[]]$options) {
    $reply = Invoke-GhozttyIpc -Action $action -Arguments $options
    if (-not $reply -or -not $reply.success) { throw "IPC $action failed: $($reply.error)" }
}
function Click-Element([string]$id) {
    $pt = Eval "(() => { const r = document.getElementById('$id').getBoundingClientRect(); return {x:r.x+r.width/2,y:r.y+r.height/2}; })()"
    foreach ($type in @('mousePressed','mouseReleased')) {
        [void](Invoke-Cdp $script:conn 'Input.dispatchMouseEvent' @{
            type=$type; x=[double]$pt.x; y=[double]$pt.y; button='left'; clickCount=1
        })
    }
}
function Eval([string]$js) { return Invoke-CdpEval -Conn $script:conn -Expression $js }
function Wait-Page([string]$js, [int]$seconds = 8) {
    $end = (Get-Date).AddSeconds($seconds)
    do { try { if ((Eval $js) -eq $true) { return $true } } catch { }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $end)
    return $false
}
function Click-Nav([int]$slot) {
    # Native nav strip: back is slot 0, forward is slot 1. Use a posted mouse
    # event at the real child HWND, never Page.navigate/history.go or reload.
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
function Probe([string]$label, [bool]$html, [string]$url) {
    $ready = if ($html) { "document.body && document.getElementById('T4672_HTML_MARKER') !== null" } else { "document.querySelector('img') !== null && document.querySelector('img').complete && document.querySelector('img').naturalWidth === 2400 && document.getElementById('T4672_HTML_MARKER') === null" }
    $dom = Wait-Page $ready
    $address = [string](Eval 'location.href')
    $title = [string](Eval 'document.title')
    $state = (Eval 'JSON.stringify({length:history.length,marker:!!document.getElementById("T4672_HTML_MARKER")})')
    $nav = Invoke-Cdp $script:conn 'Page.getNavigationHistory'
    $length = [int](Eval 'history.length')
    $expectedLength = $script:baseHistory + $(if ($script:navigated) { 1 } else { 0 })
    $expectedIndex = $script:baseIndex + $(if ($html) { 0 } else { 1 })
    Write-Host "EVIDENCE $label url=$address title=$title state=$state DOM=$dom history=$length CDP-index=$($nav.currentIndex) CDP-entries=$(@($nav.entries).Count) (initial=$($script:baseHistory),$($script:baseIndex))"
    Assert ($length -eq $expectedLength -and [int]$nav.currentIndex -eq $expectedIndex) "$label history length/index match (no duplicate entries)"
    Assert ($address -eq $url -and $dom) "$label URL and DOM match $(if ($html) { 'HTML' } else { 'image' })"
    if (-not $dom) { return }
    if ($html) {
        $css = [string](Eval 'getComputedStyle(document.body).backgroundColor')
        Assert ($title -eq 'T4672 HTML page' -and $css -eq 'rgb(0, 221, 238)') "$label HTML title and layout match (not visible pixels)"
        # CDP input is a trusted renderer click, not a JS invocation of click().
        $before = [int](Eval '+document.getElementById("T4672_COUNT").textContent')
        Click-Element 'T4672_CONTROL'
        Assert (Wait-Page "document.getElementById('T4672_COUNT').textContent === '$($before + 1)'") "$label HTML control increments from $before to $($before + 1)"
    }
}

Add-Type -AssemblyName System.Drawing
$work = Join-Path $repo "temp\scratch\T4672-$PID-$([Guid]::NewGuid().ToString('N'))"
[void](New-Item -ItemType Directory -Force -Path $work)
$html = Join-Path $work 'index.html'; $image = Join-Path $work 'image.png'
[System.IO.File]::WriteAllText($html, '<!doctype html><html><head><title>T4672 HTML page</title><style>html,body{margin:0;background:#00ddee;color:#000}#T4672_HTML_MARKER{font-size:54px}</style></head><body><h1 id="T4672_HTML_MARKER">T4672 HTML RESTORED</h1><button id="T4672_CONTROL" onclick="document.getElementById(''T4672_COUNT'').textContent=String(+document.getElementById(''T4672_COUNT'').textContent+1)">Count</button><span id="T4672_COUNT">0</span><a id="T4672_IMAGE_LINK" href="image.png">Open image</a></body></html>')
$bitmap = New-Object System.Drawing.Bitmap(2400, 1800)
try {
    $paint = [System.Drawing.Graphics]::FromImage($bitmap)
    try { $paint.Clear([System.Drawing.Color]::FromArgb(238,17,34)) } finally { $paint.Dispose() }
    $bitmap.Save($image, [System.Drawing.Imaging.ImageFormat]::Png)
} finally { $bitmap.Dispose() }
$port = Resolve-TestPort -Name 't4672-http'
$server = Start-Job -ArgumentList $port,$work -ScriptBlock {
    param($p,$dir)
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://127.0.0.1:$p/"); $listener.Start()
    'ready'
    try { while ($listener.IsListening) {
        $pending = $listener.GetContextAsync()
        while (-not $pending.Wait(250)) { }
        $ctx = $pending.Result
        $name = if ($ctx.Request.Url.AbsolutePath -eq '/image.png') { 'image.png' } else { 'index.html' }
        $body = [System.IO.File]::ReadAllBytes((Join-Path $dir $name))
        $ctx.Response.ContentType = if ($name -eq 'image.png') { 'image/png' } else { 'text/html; charset=utf-8' }
        $ctx.Response.ContentLength64 = $body.Length
        $ctx.Response.OutputStream.Write($body,0,$body.Length); $ctx.Response.Close()
    } } finally { $listener.Stop(); $listener.Close() }
}
$errlog = Join-Path $work 'app-stderr.log'
Start-TestForegroundWatch
$td = New-TestDesktop
# An existing WebView2 process keeps its original CDP port. Give this run a
# private browser profile so a red-alone retry never attaches to a prior run.
$previousLocalAppData = $env:LOCALAPPDATA
$privateLocalAppData = Join-Path $work 'localappdata'
[void](New-Item -ItemType Directory -Force -Path $privateLocalAppData)
$env:LOCALAPPDATA = $privateLocalAppData
$script:conn = $null
try {
    $end = (Get-Date).AddSeconds(10)
    do {
        $signal = Receive-Job $server -ErrorAction Stop
        if ($signal -eq 'ready') { break }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $end)
    if ($signal -ne 'ready') { throw 'loopback fixture did not start' }
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @('--config-default-files=false', '--session-persistence=false', '--macos-window-mode=single', '--initial-window=false')
    foreach ($source in @('http', 'file')) {
        $page = if ($source -eq 'http') { "http://127.0.0.1:$port/index.html" } else { $html }
        Request 'new-window' @("--target=t4672-$source", '--focus')
        Request 'split' @("--target=t4672-$source", "--name=t4672-view-$source", "--view=$page")
        $script:top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
        if ($script:top -eq [IntPtr]::Zero) { throw 'test desktop has no GhozttyWindow' }
        $script:conn = $null
        $end = (Get-Date).AddSeconds(15)
        do {
            foreach ($target in @(Get-CdpTargets -Port $cdpPort)) {
                $candidate = $null
                try { $candidate = Connect-Cdp -WebSocketUrl $target.webSocketDebuggerUrl
                    $candidateUrl = [string](Invoke-CdpEval $candidate 'location.href')
                    $correctSource = if ($source -eq 'http') { $candidateUrl -eq $page } else { $candidateUrl -match '^https://ghoztty-page/.*index\.html$' }
                    if ($correctSource -and (Invoke-CdpEval $candidate '!!document.getElementById("T4672_HTML_MARKER")') -eq $true) { $script:conn = $candidate; break }
                } catch { }
                Close-Cdp $candidate
            }
            if (-not $script:conn) { Start-Sleep -Milliseconds 300 }
        } while (-not $script:conn -and (Get-Date) -lt $end)
        if (-not $script:conn) { throw "${source}: no CDP target with fixture HTML" }
        $pageUrl = [string](Eval 'location.href')
        $linkUrl = [string](Eval 'document.getElementById("T4672_IMAGE_LINK").href')
        $imageUrl = [Uri]::new([Uri]$pageUrl, 'image.png').AbsoluteUri
        Assert ($linkUrl -eq $imageUrl) "$source fixture links to its own same-pane image ($linkUrl)"
        $script:baseHistory = [int](Eval 'history.length')
        $script:baseIndex = [int](Invoke-Cdp $script:conn 'Page.getNavigationHistory').currentIndex
        $script:navigated = $false
        Probe "$source initial" $true $pageUrl
        for ($cycle = 0; $cycle -le 2; $cycle++) {
            if ($cycle -eq 0) {
                Click-Element 'T4672_IMAGE_LINK'
            } else { Click-Nav 1 }
            $script:navigated = $true
            Probe "$source cycle $cycle image" $false $imageUrl
            # Negative control leaves the real image in place for one probe.
            if ($NegativeControl -and $source -eq 'http' -and $cycle -eq 0) {
                Probe 'omitted Back' $true $pageUrl
            }
            Click-Nav 0
            Probe "$source cycle $cycle back BEFORE workspace switch" $true $pageUrl
        }
        # The debug workspace seam switches inside the isolated app; no live
        # sidebar or interactive desktop is touched. Check the active workspace.
        Request 'new-window' @('--target=t4672-other', '--focus')
        $ws = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=state')
        Assert ($ws -and $ws.data.active -eq 't4672-other') "$source other workspace actually appears on show"
        Request 'new-window' @("--target=t4672-$source", '--focus')
        $ws = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=state')
        Assert ($ws -and $ws.data.active -eq "t4672-$source") "$source original workspace actually returns on show"
        Probe "$source back AFTER workspace switch" $true $pageUrl
        for ($cycle = 1; $cycle -le 2; $cycle++) {
            Click-Nav 1
            Probe "$source post-switch cycle $cycle image" $false $imageUrl
            Click-Nav 0
            Probe "$source post-switch cycle $cycle back" $true $pageUrl
        }
        Close-Cdp $script:conn; $script:conn = $null
    }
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
if ($script:fail -eq 0 -and -not $NegativeControl -and (Test-TestBodyComplete)) {
    & powershell -NoProfile -File (Join-Path $repo 'scripts\guard-due.ps1') update -Guard viewer-image-back-repaint -Repo $repo
    if ($LASTEXITCODE -ne 0) { $script:fail++ }
}
Write-TestVerdict -Label 'viewer-image-back-repaint' -Pass $script:pass -Fail $script:fail
