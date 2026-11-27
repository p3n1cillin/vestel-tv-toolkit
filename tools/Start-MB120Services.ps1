[CmdletBinding()]
param(
    [string]$TvAddress = '',
    [int]$ControlPort = 1986,
    [int]$SshPort = 2222,
    [int]$TimeoutMilliseconds = 5000
)

$ErrorActionPreference = 'Stop'

if (-not $TvAddress) {
    if ($env:TV_HOST) {
        $TvAddress = $env:TV_HOST
    } else {
        $TvAddress = & python (Join-Path $PSScriptRoot 'mb120_discovery.py') --port $ControlPort
        if ($LASTEXITCODE -ne 0 -or -not $TvAddress) { throw 'The TV was not found on the local network.' }
        $TvAddress = $TvAddress.Trim()
    }
}
$client = [System.Net.Sockets.TcpClient]::new()

try {
    $connect = $client.ConnectAsync($TvAddress, $ControlPort)
    if (-not $connect.Wait($TimeoutMilliseconds)) {
        throw "The TV did not answer on $TvAddress`:$ControlPort."
    }

    $stream = $client.GetStream()
    $payload = [System.Text.Encoding]::ASCII.GetBytes(
        "sh /data/codex-ssh/start.sh`n"
    )
    $stream.Write($payload, 0, $payload.Length)
    $stream.Flush()
}
finally {
    $client.Dispose()
}

$deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMilliseconds)
do {
    $probe = [System.Net.Sockets.TcpClient]::new()
    try {
        $connected = $probe.ConnectAsync($TvAddress, $SshPort).Wait(500)
        if ($connected -and $probe.Connected) {
            Write-Host "TV services are ready."
            Write-Host 'Launcher on the TV: http://127.0.0.1:8090/'
            Write-Host "SSH helper: python .\tools\mb120_ssh.py"
            exit 0
        }
    }
    finally {
        $probe.Dispose()
    }
    Start-Sleep -Milliseconds 250
} while ([DateTime]::UtcNow -lt $deadline)

throw "The startup command was sent, but SSH did not become ready."
