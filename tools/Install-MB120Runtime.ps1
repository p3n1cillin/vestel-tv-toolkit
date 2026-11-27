[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$cacheDir = Join-Path $projectRoot '.runtime-cache'
$runtimeFile = Join-Path $cacheDir 'busybox-armv7l-1.31.0'
$downloadUrl = 'https://busybox.net/downloads/binaries/1.31.0-defconfig-multiarch-musl/busybox-armv7l'
$expectedSha256 = 'cd04052b8b6885f75f50b2a280bfcbf849d8710c8e61d369c533acf307eda064'
$sshHelper = Join-Path $PSScriptRoot 'mb120_ssh.py'

New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
if (-not (Test-Path -LiteralPath $runtimeFile)) {
    Invoke-WebRequest -UseBasicParsing -Uri $downloadUrl -OutFile $runtimeFile
}

$actualSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $runtimeFile).Hash.ToLowerInvariant()
if ($actualSha256 -ne $expectedSha256) {
    throw "Runtime checksum mismatch. Expected $expectedSha256, received $actualSha256."
}

& python $sshHelper 'mkdir -p /data/codex-runtime/bin'
if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the TV runtime directory.' }

& python $sshHelper --upload $runtimeFile /data/codex-runtime/busybox
if ($LASTEXITCODE -ne 0) { throw 'Could not upload the TV runtime.' }

& python $sshHelper "chmod 755 /data/codex-runtime/busybox; /data/codex-runtime/busybox --install -s /data/codex-runtime/bin; /data/codex-runtime/busybox sha256sum /data/codex-runtime/busybox; /data/codex-runtime/busybox | head -1"
if ($LASTEXITCODE -ne 0) { throw 'The TV rejected the private runtime.' }

Write-Host 'Private MB120 runtime installed under /data/codex-runtime.'
Write-Host 'The original read-only TV operating system was not changed.'

