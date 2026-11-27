param(
    [Parameter(Mandatory = $true)]
    [string]$Path
)

$resolved = (Resolve-Path -LiteralPath $Path).Path
$bytes = [System.IO.File]::ReadAllBytes($resolved)

if ($bytes.Length -lt 32) {
    throw "The file is too short to be an MB120 EFSL profile."
}

$magic = [System.Text.Encoding]::ASCII.GetString($bytes, 0, 4)
if ($magic -ne 'EFSL') {
    throw "Unexpected profile signature '$magic'; expected EFSL."
}

$nameBytes = $bytes[16..31]
$zero = [Array]::IndexOf($nameBytes, [byte]0)
if ($zero -ge 0) {
    $nameBytes = $nameBytes[0..($zero - 1)]
}

$profileName = [System.Text.Encoding]::ASCII.GetString($nameBytes)
$declaredLength = [System.BitConverter]::ToUInt32($bytes, 8)
$hash = Get-FileHash -LiteralPath $resolved -Algorithm SHA256

[PSCustomObject]@{
    File            = $resolved
    ProfileName     = $profileName
    Signature       = $magic
    ContainerVersion = [System.BitConverter]::ToUInt32($bytes, 4)
    DeclaredLength  = $declaredLength
    FileLength      = $bytes.Length
    SHA256          = $hash.Hash
}

