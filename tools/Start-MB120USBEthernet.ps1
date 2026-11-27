[CmdletBinding()]
param(
    [string]$TvAddress = '169.254.62.61',
    [string]$PcInterface = 'Ethernet',
    [string]$MaintenanceHost = '',
    [switch]$EnableAtBoot,
    [switch]$Stop
)
$ErrorActionPreference = 'Stop'
$helper = Join-Path $PSScriptRoot 'mb120_ssh.py'
function Invoke-Maintenance([string]$Command) {
    $arguments = @($helper)
    if ($MaintenanceHost) { $arguments += @('--host', $MaintenanceHost) }
    $arguments += @('-c', $Command)
    & python @arguments
    if ($LASTEXITCODE -ne 0) { throw 'TV maintenance command failed.' }
}
if ($Stop) {
    Invoke-Maintenance 'sh /data/codex-ssh/usb-ethernet.sh disable; sh /data/codex-ssh/usb-ethernet.sh stop'
    return
}
$adapter = Get-NetAdapter -Name $PcInterface
if ($adapter.MacAddress -ne '60-CF-84-A9-CF-E2') {
    throw 'This recovery setup targets the dedicated TV Ethernet port (60-CF-84-A9-CF-E2), not the normal network port.'
}
$addresses = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 |
    Where-Object { $_.AddressState -eq 'Preferred' -and $_.IPAddress -ne '127.0.0.1' })
if ($addresses.Count -ne 1) { throw 'The dedicated TV port must have one preferred IPv4 address.' }
$sourceAddress = $addresses[0].IPAddress
foreach ($address in @($TvAddress, $sourceAddress)) {
    $parsed = [Net.IPAddress]::Parse($address)
    if ($parsed.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or $parsed.ToString() -ne $address) {
        throw 'Only canonical IPv4 addresses are supported.'
    }
}
if ((($TvAddress -split '\.')[0..2] -join '.') -ne (($sourceAddress -split '\.')[0..2] -join '.')) {
    throw 'For this direct-link setup, select a TV address in the same /24 as the PC Ethernet address.'
}
Invoke-Maintenance "sh /data/codex-ssh/usb-ethernet.sh start $TvAddress $sourceAddress"
# Allow PHY negotiation and Windows link-local address recovery after a restart.
$deadline = [DateTime]::UtcNow.AddSeconds(30)
$ready = $false
while ([DateTime]::UtcNow -lt $deadline) {
    $probe = [Net.Sockets.TcpClient]::new([Net.Sockets.AddressFamily]::InterNetwork)
    try {
        $probe.Client.Bind([Net.IPEndPoint]::new([Net.IPAddress]::Parse($sourceAddress), 0))
        $ready = $probe.ConnectAsync($TvAddress, 2222).Wait(800) -and $probe.Connected
    } catch { $ready = $false } finally { $probe.Dispose() }
    if ($ready) { break }
    Start-Sleep -Milliseconds 500
}
if (-not $ready) { throw 'The cable endpoint did not become ready within 30 seconds; Wi-Fi was not changed.' }
& python $helper --host $TvAddress --source-address $sourceAddress -c 'id; uptime'
if ($LASTEXITCODE -ne 0) { throw 'The userspace driver started, but pinned-key SSH over the cable did not pass.' }
if ($EnableAtBoot) { Invoke-Maintenance 'sh /data/codex-ssh/usb-ethernet.sh enable' }
Write-Host "USB Ethernet verified: TV $TvAddress, PC $sourceAddress."
Write-Host "Cable SSH: python .\tools\mb120_ssh.py --host $TvAddress --source-address $sourceAddress"
Write-Host 'Wi-Fi remains the internet connection; no PC network settings or default route were changed.'
