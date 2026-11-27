[CmdletBinding()]
param([string]$MaintenanceHost = '')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$helper = Join-Path $PSScriptRoot 'mb120_ssh.py'
$binary = Join-Path $root '.runtime-cache/mb120_ecm'
function Tv([Parameter(ValueFromRemainingArguments)] [string[]]$Arguments) {
    $extra = @()
    if ($MaintenanceHost) { $extra = @('--host', $MaintenanceHost) }
    & python $helper @extra @Arguments
    if ($LASTEXITCODE -ne 0) { throw 'Router-support staging failed; current cable mode was not intentionally stopped.' }
}
& (Join-Path $PSScriptRoot 'Build-MB120USBEthernet.ps1')
$expected = (Get-FileHash -LiteralPath $binary -Algorithm SHA256).Hash.ToLowerInvariant()
$tag = 'router-support-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')
Tv --upload $binary /data/codex-runtime/mb120_ecm.next
Tv --upload (Join-Path $PSScriptRoot 'mb120-usb-ethernet.sh') /data/codex-ssh/usb-ethernet.sh.next
Tv --upload (Join-Path $PSScriptRoot 'mb120-lan-route.sh') /data/codex-ssh/lan-route.sh.next
$command = @'
set -eu
BB=/data/codex-runtime/busybox
ACTUAL=$($BB sha256sum /data/codex-runtime/mb120_ecm.next | cut -d' ' -f1)
[ "$ACTUAL" = '__HASH__' ] || { echo 'Binary checksum mismatch'; exit 1; }
chmod 700 /data/codex-runtime/mb120_ecm.next
/data/codex-runtime/mb120_ecm.next --selftest
sh -n /data/codex-ssh/usb-ethernet.sh.next
sh -n /data/codex-ssh/lan-route.sh.next
RECOVERY=/data/codex-recovery/__TAG__
mkdir -p "$RECOVERY"
cp -p /data/codex-runtime/mb120_ecm "$RECOVERY/mb120_ecm"
cp -p /data/codex-ssh/usb-ethernet.sh "$RECOVERY/usb-ethernet.sh"
chmod 700 /data/codex-ssh/usb-ethernet.sh.next /data/codex-ssh/lan-route.sh.next
mv /data/codex-runtime/mb120_ecm.next /data/codex-runtime/mb120_ecm
mv /data/codex-ssh/usb-ethernet.sh.next /data/codex-ssh/usb-ethernet.sh
mv /data/codex-ssh/lan-route.sh.next /data/codex-ssh/lan-route.sh
echo 'Router-mode support installed; existing direct mode, routes and boot marker unchanged.'
echo "Recovery: $RECOVERY"
'@
Tv -c ($command.Replace('__HASH__', $expected).Replace('__TAG__', $tag))
Write-Host 'Router support staged. No router-mode activation or network restart was performed.'
