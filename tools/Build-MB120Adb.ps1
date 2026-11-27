[CmdletBinding()]
param([string]$Compiler = '')
# Builds the TV-side Fire TV control client (static ARMv7, like mb120_ecm).
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $Compiler) {
    $Compiler = Join-Path $root '.runtime-cache/build-tools/gcc-arm-11.2-2022.02-mingw-w64-i686-arm-none-linux-gnueabihf/bin/arm-none-linux-gnueabihf-gcc.exe'
}
if (-not (Test-Path -LiteralPath $Compiler)) { throw 'The ARM userspace cross compiler was not found. Provide -Compiler.' }
$output = Join-Path $root '.runtime-cache/mb120_adb'
& $Compiler -std=c11 -O2 -Wall -Wextra -Werror -static -march=armv7-a -mfpu=vfpv3-d16 -mfloat-abi=hard (Join-Path $root 'firetv/mb120_adb.c') -o $output
if ($LASTEXITCODE -ne 0) { throw 'Fire TV client build failed.' }
Get-FileHash -LiteralPath $output -Algorithm SHA256
