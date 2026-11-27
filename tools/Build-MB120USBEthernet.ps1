[CmdletBinding()]
param([string]$Compiler = '')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $Compiler) {
    $Compiler = Join-Path $root '.runtime-cache/build-tools/gcc-arm-11.2-2022.02-mingw-w64-i686-arm-none-linux-gnueabihf/bin/arm-none-linux-gnueabihf-gcc.exe'
}
if (-not (Test-Path -LiteralPath $Compiler)) { throw 'The ARM userspace cross compiler was not found. Provide -Compiler.' }
$output = Join-Path $root '.runtime-cache/mb120_ecm'
& $Compiler -std=c11 -O2 -Wall -Wextra -Werror -static -march=armv7-a -mfpu=vfpv3-d16 -mfloat-abi=hard (Join-Path $root 'driver/userspace_ecm/mb120_ecm.c') -o $output
if ($LASTEXITCODE -ne 0) { throw 'Userspace driver build failed.' }
Get-FileHash -LiteralPath $output -Algorithm SHA256
