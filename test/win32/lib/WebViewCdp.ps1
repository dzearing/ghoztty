<#
Drive a WebView2 page from an acceptance script over the DevTools protocol
(T1702).

THE GAP. A viewer pane is a Chromium page, and the background test desktop has
no input desktop: SendInput and CopyFromScreen are dead there (T233), and a
Chromium window takes no posted WM_CHAR. So a script can prove a page OPENED but
cannot drive or read it without this file. It was written for the feedback
composer (T1702), which T3962 deleted with its harnesses and its composer
helpers; viewer-image.ps1 is what uses the generic half now.

THE ROUTE. The WebView2 runtime honours WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS
from the environment of the process that creates the environment - and it does
so inside EmbeddedBrowserWebView.dll, not only in WebView2Loader.dll, so our
loader-less entry point (webview2.zig) gets it too. Verified on this box on
2026-09-23 against runtime 153.0.4234.48: the browser process came up with
`--remote-debugging-port=<n>` on its command line and /json/list answered. That
means NO product code is involved: the app never reads this variable, it is the
runtime's own switch, and a release build is no different from a debug one -
which is also why it is set only in the environment of the app a test launches,
never globally.

Three consequences to keep in mind:

  * Arm BEFORE launch. The switch is read when the browser process starts, i.e.
    when the app's shared environment is created on the first viewer pane. An
    app that already has one ignores a later change.
  * The port is per browser process, and there is ONE per app (one shared
    environment, one user-data folder). Every page of that app - each viewer
    pane - is a separate target on the same port.
  * A browser process that ALREADY runs on the same user-data folder is reused
    and keeps its own switches. The debug build's folder is not the release
    build's (paths.userDataFolder), and the harness's shared kill clears repo
    instances,
    so in practice the switch sticks; Get-CdpTargets answering nothing is
    the symptom if it ever does not. The same reuse bites a script that
    launches a SECOND app while the first still runs: the second app's pages
    land on the first app's port. Arm one port for the whole script and skip
    the targets already used (T1703).

USE

    . (Join-Path $PSScriptRoot 'lib\FreePort.ps1')
    . (Join-Path $PSScriptRoot 'lib\WebViewCdp.ps1')
    $cdpPort = Enable-WebViewCdp            # before Start-OnTestDesktop
    ... launch the app, open a viewer pane ...
    $t = Get-CdpTargets $cdpPort | Select-Object -First 1
    $c = Connect-Cdp $t
    (Invoke-CdpEval $c 'document.title')     # a value, read back
    Close-Cdp $c

Acceptance: test\win32\viewer-image.ps1 (its CDP-driven sections).
#>

# No Set-StrictMode here: a dot-sourced file's strict mode becomes the CALLER's,
# and the harnesses this serves were not written under it.

$script:WebViewCdpEnvVar = 'WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'

# Draw a port, and arm every ghoztty this script launches afterwards to expose
# its WebView2 browser on it. Needs lib\FreePort.ps1 dot-sourced first.
function Enable-WebViewCdp {
    param([int]$Port = 0)
    $p = Resolve-TestPort -Name 'webview-cdp' -Port $Port
    Set-Item -Path "env:$script:WebViewCdpEnvVar" -Value "--remote-debugging-port=$p"
    return $p
}

# Stop arming later launches (an app already running keeps its port).
function Disable-WebViewCdp {
    Remove-Item -Path "env:$script:WebViewCdpEnvVar" -ErrorAction SilentlyContinue
}

# The debuggable targets on a port, or an empty list when nothing answers.
function Get-CdpTargets {
    param([Parameter(Mandatory = $true)][int]$Port)
    try {
        $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 `
            -Uri "http://127.0.0.1:$Port/json/list"
    } catch {
        return @()
    }
    $list = $r.Content | ConvertFrom-Json
    return @($list | Where-Object { $_.type -eq 'page' })
}

# Open a session on one target's websocket.
function Connect-Cdp {
    param(
        [Parameter(Mandatory = $true)][string]$WebSocketUrl,
        [int]$TimeoutMs = 5000
    )
    $ws = New-Object System.Net.WebSockets.ClientWebSocket
    $task = $ws.ConnectAsync([Uri]$WebSocketUrl, [System.Threading.CancellationToken]::None)
    if (-not $task.Wait($TimeoutMs) -or $ws.State -ne [System.Net.WebSockets.WebSocketState]::Open) {
        $ws.Dispose()
        throw "CDP: could not open $WebSocketUrl within $TimeoutMs ms"
    }
    return [pscustomobject]@{ Ws = $ws; NextId = 1; Url = $WebSocketUrl }
}

function Close-Cdp {
    param($Conn)
    if (-not $Conn) { return }
    try {
        if ($Conn.Ws.State -eq [System.Net.WebSockets.WebSocketState]::Open) {
            [void]$Conn.Ws.CloseAsync(
                [System.Net.WebSockets.WebSocketCloseStatus]::NormalClosure, 'done',
                [System.Threading.CancellationToken]::None).Wait(2000)
        }
    } catch {}
    $Conn.Ws.Dispose()
}

# One whole message off the socket, or $null when the deadline passes.
function Receive-CdpMessage {
    param($Conn, [datetime]$Deadline)
    $buf = New-Object byte[] 65536
    $ms = New-Object System.IO.MemoryStream
    try {
        while ($true) {
            $left = [int]($Deadline - (Get-Date)).TotalMilliseconds
            if ($left -le 0) { return $null }
            $seg = New-Object System.ArraySegment[byte] -ArgumentList @(, $buf)
            $task = $Conn.Ws.ReceiveAsync($seg, [System.Threading.CancellationToken]::None)
            if (-not $task.Wait($left)) { return $null }
            $res = $task.Result
            if ($res.MessageType -eq [System.Net.WebSockets.WebSocketMessageType]::Close) {
                throw 'CDP: the target closed the session'
            }
            $ms.Write($buf, 0, $res.Count)
            if ($res.EndOfMessage) { break }
        }
        return [System.Text.Encoding]::UTF8.GetString($ms.ToArray())
    } finally {
        $ms.Dispose()
    }
}

# Call one protocol method and return its `result`. Events that arrive in the
# meantime are skipped; a protocol error THROWS with the method named, so a
# caller's assertion never scores an error object as an answer.
function Invoke-Cdp {
    param(
        [Parameter(Mandatory = $true)]$Conn,
        [Parameter(Mandatory = $true)][string]$Method,
        [hashtable]$Params = @{},
        [int]$TimeoutMs = 5000
    )
    $id = $Conn.NextId
    $Conn.NextId = $id + 1
    $json = @{ id = $id; method = $Method; params = $Params } | ConvertTo-Json -Depth 10 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $seg = New-Object System.ArraySegment[byte] -ArgumentList @(, $bytes)
    $send = $Conn.Ws.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true,
        [System.Threading.CancellationToken]::None)
    if (-not $send.Wait($TimeoutMs)) { throw "CDP: $Method could not be sent" }

    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    while ($true) {
        $text = Receive-CdpMessage -Conn $Conn -Deadline $deadline
        if ($null -eq $text) { throw "CDP: $Method got no answer within $TimeoutMs ms" }
        $msg = $text | ConvertFrom-Json
        if (-not ($msg.PSObject.Properties.Name -contains 'id')) { continue }
        if ($msg.id -ne $id) { continue }
        if ($msg.PSObject.Properties.Name -contains 'error') {
            throw "CDP: $Method failed: $($msg.error.message)"
        }
        return $msg.result
    }
}

# Evaluate an expression in the page and return its value. A thrown exception
# in the page is a THROW here, not a value.
function Invoke-CdpEval {
    param([Parameter(Mandatory = $true)]$Conn, [Parameter(Mandatory = $true)][string]$Expression)
    $r = Invoke-Cdp $Conn 'Runtime.evaluate' @{ expression = $Expression; returnByValue = $true }
    if ($r.PSObject.Properties.Name -contains 'exceptionDetails') {
        throw "CDP: page threw evaluating '$Expression': $($r.exceptionDetails.text)"
    }
    if ($r.result.PSObject.Properties.Name -contains 'value') { return $r.result.value }
    return $null
}
