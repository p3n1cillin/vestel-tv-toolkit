[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]$Ssid,
    [Parameter(Mandatory)] [string]$Password,
    [string]$TvHost = ''
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$sshHelper = Join-Path $PSScriptRoot 'mb120_ssh.py'

Write-Host "`n  === MB120 Wi-Fi Configuration Patch ===" -ForegroundColor Cyan
Write-Host "  Target SSID    : $Ssid" -ForegroundColor White
Write-Host "  Target Password: (hidden)" -ForegroundColor Yellow

$patchScript = Join-Path $PSScriptRoot 'patch_wifi.py'
@'
import sys, sqlite3, subprocess
from pathlib import Path

if len(sys.argv) < 3:
    sys.exit('usage: patch_wifi.py SSID PASSWORD')
ssid, password = sys.argv[1], sys.argv[2]

db_path = Path('/conf/sqlite_db/settingsDB.db')
if not db_path.exists():
    print(f"Error: {db_path} does not exist")
    sys.exit(1)

conn = sqlite3.connect(str(db_path))
cur = conn.cursor()
cur.execute('SELECT m_wifi_profiles FROM Settings')
row = cur.fetchone()
if not row or not row[0]:
    print("Error: No wifi profiles found in Settings")
    sys.exit(1)

blob = bytearray(row[0])
# Profile 1 is offset 124..248
p1_offset = 124
ssid_bytes = ssid.encode('utf-8')[:32]
blob[p1_offset : p1_offset + 32] = ssid_bytes + b'\x00' * (32 - len(ssid_bytes))

pass_bytes = password.encode('utf-8')[:63]
blob[p1_offset + 38] = len(pass_bytes)
blob[p1_offset + 39 : p1_offset + 102] = pass_bytes + b'\x00' * (63 - len(pass_bytes))

cur.execute('UPDATE Settings SET m_wifi_profiles = ?', (bytes(blob),))
conn.commit()
conn.close()
print(f"Successfully updated WiFi profile in settingsDB.db for '{ssid}'!")
'@ | Set-Content -Path $patchScript -Encoding UTF8

Write-Host "  Patch script generated at $patchScript" -ForegroundColor DarkCyan
