[CmdletBinding()]
param(
    [string]$Host_ = '',
    [switch]$Brief
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$sshHelper = Join-Path $PSScriptRoot 'mb120_ssh.py'
$browserHelper = Join-Path $PSScriptRoot 'mb120_browser.py'

function Write-Section($title) { Write-Host "`n  $title" -ForegroundColor Cyan; Write-Host ('  ' + ('-' * ($title.Length))) -ForegroundColor DarkCyan }
function Write-Ok($msg) { Write-Host "    [OK]   $msg" -ForegroundColor Green }
function Write-Warn($msg) { Write-Host "    [WARN] $msg" -ForegroundColor Yellow }
function Write-Fail($msg) { Write-Host "    [FAIL] $msg" -ForegroundColor Red }

# --- Resolve TV address ---
$candidates = @()
if ($Host_) { $candidates = @($Host_) }
elseif ($env:TV_HOST) { $candidates = @($env:TV_HOST) }
else {
    $resolved = & python (Join-Path $PSScriptRoot 'mb120_discovery.py') 2>$null
    if ($LASTEXITCODE -eq 0 -and $resolved) { $candidates = @($resolved.Trim()) }
}

$tv = $null
foreach ($c in $candidates) {
    $probe = [System.Net.Sockets.TcpClient]::new()
    try {
        if ($probe.ConnectAsync($c, 2222).Wait(500)) { $tv = $c; break }
    } catch {} finally { $probe.Dispose() }
    $probe = [System.Net.Sockets.TcpClient]::new()
    try {
        if ($probe.ConnectAsync($c, 1986).Wait(500)) { $tv = $c; break }
    } catch {} finally { $probe.Dispose() }
}
if (-not $tv) {
    Write-Host "`n  MB120 Diagnostic Report" -ForegroundColor Cyan
    Write-Fail "No TV found at $($candidates -join ', '). Is it powered on?"
    exit 1
}

Write-Host ""
Write-Host "  +-----------------------------------------+" -ForegroundColor DarkCyan
Write-Host "  |       MB120 Diagnostic Report           |" -ForegroundColor Cyan
Write-Host "  |       TV: $($tv.PadRight(30))|" -ForegroundColor White
Write-Host "  +-----------------------------------------+" -ForegroundColor DarkCyan

# --- Port scan ---
Write-Section "Port Connectivity"
$ports = @(
    @{Port=1986; Name='Aurora command'},
    @{Port=2222; Name='SSH (Dropbear)'},
    @{Port=4725; Name='Opera DevTools'}
)
foreach ($p in $ports) {
    $s = [System.Net.Sockets.TcpClient]::new()
    try {
        $ok = $s.ConnectAsync($tv, $p.Port).Wait(800)
        if ($ok -and $s.Connected) { Write-Ok "$($p.Name) (port $($p.Port))" }
        else { Write-Warn "$($p.Name) (port $($p.Port)) - not reachable" }
    } catch { Write-Warn "$($p.Name) (port $($p.Port)) - not reachable" }
    finally { $s.Dispose() }
}

# --- SSH diagnostics ---
Write-Section "SSH System Diagnostics"
try {
    $cmd = @'
echo "IP=$(/sbin/ifconfig eth1 2>/dev/null | grep 'inet addr' | cut -d: -f2 | cut -d' ' -f1)"
echo "GATEWAY=$(/sbin/route -n 2>/dev/null | awk '$1 == "0.0.0.0" {print $2}')"
echo "UPTIME=$(cut -d. -f1 /proc/uptime)"
echo "MEM_TOTAL=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
echo "MEM_FREE=$(awk '/^MemFree:/ {print $2}' /proc/meminfo)"
echo "DATA_FREE=$(df -k /data 2>/dev/null | awk 'NR==2 {print $4}')"
echo "LOAD=$(cut -d' ' -f1-3 /proc/loadavg)"
echo "KERNEL=$(uname -r)"
echo "PROCS=$(ps | wc -l)"
echo "SSH_PID=$(cat /data/codex-ssh/dropbear.pid 2>/dev/null || pidof dropbear 2>/dev/null | cut -d' ' -f1)"
echo "NETWATCH_PID=$(cat /data/codex-ssh/netwatch.pid 2>/dev/null)"
echo "DNS=$(cat /etc/resolv.conf 2>/dev/null | grep nameserver | head -1 | awk '{print $2}')"
echo "HTTPD_UP=$(netstat -lnt 2>/dev/null | grep -q ':8090 ' && echo yes || echo no)"
echo "SSH_UP=$(netstat -lnt 2>/dev/null | grep -q ':2222 ' && echo yes || echo no)"
echo "NETWATCH_UP=$([ -f /data/codex-ssh/netwatch.pid ] && kill -0 $(cat /data/codex-ssh/netwatch.pid 2>/dev/null) 2>/dev/null && echo yes || echo no)"
'@
    $diag = $cmd | & python $sshHelper --host $tv --stdin 2>&1
    if ($LASTEXITCODE -ne 0) { throw "SSH command failed: $diag" }

    $info = @{}
    foreach ($line in ($diag -split "`n")) {
        $line = $line.Trim()
        if ($line -match '^(\w+)=(.*)$') { $info[$Matches[1]] = $Matches[2] }
    }

    # Network
    Write-Section "Network"
    if ($info['IP']) { Write-Ok "IPv4 address: $($info['IP'])" } else { Write-Fail "No IPv4 address on eth1" }
    if ($info['GATEWAY']) { Write-Ok "Default gateway: $($info['GATEWAY'])" } else { Write-Warn "No default gateway" }
    if ($info['DNS']) { Write-Ok "DNS nameserver: $($info['DNS'])" } else { Write-Warn "No DNS resolver configured" }

    # Services
    Write-Section "Services"
    if ($info['SSH_UP'] -eq 'yes') { Write-Ok "SSH (Dropbear) listening on :2222 - PID $($info['SSH_PID'])" }
    else { Write-Fail "SSH is NOT listening on port 2222" }

    if ($info['HTTPD_UP'] -eq 'yes') { Write-Ok "httpd listening on 127.0.0.1:8090" }
    else { Write-Fail "httpd is NOT listening on port 8090" }

    if ($info['NETWATCH_UP'] -eq 'yes') { Write-Ok "Netwatch running - PID $($info['NETWATCH_PID'])" }
    else { Write-Warn "Netwatch is not running" }

    # System resources
    Write-Section "System Resources"
    $uptimeSec = 0
    if ($info['UPTIME']) { $uptimeSec = [int]$info['UPTIME'] }
    $days = [Math]::Floor($uptimeSec / 86400)
    $hours = [Math]::Floor(($uptimeSec % 86400) / 3600)
    $mins = [Math]::Floor(($uptimeSec % 3600) / 60)
    $uptimeStr = "$(if($days){"${days}d "})${hours}h ${mins}m"
    Write-Ok "Uptime: $uptimeStr"
    Write-Ok "Kernel: $($info['KERNEL'])"
    Write-Ok "CPU load: $($info['LOAD'])"
    Write-Ok "Processes: $($info['PROCS'])"

    $memTotal = 0
    if ($info['MEM_TOTAL']) { $memTotal = [int]$info['MEM_TOTAL'] }
    $memFree = 0
    if ($info['MEM_FREE']) { $memFree = [int]$info['MEM_FREE'] }
    $memUsedPct = if ($memTotal -gt 0) { [Math]::Round(100 * ($memTotal - $memFree) / $memTotal) } else { 0 }
    $freeStr = if ($memFree -ge 1048576) { "$([Math]::Round($memFree/1048576,1)) GB" } else { "$([Math]::Round($memFree/1024)) MB" }
    $totalStr = if ($memTotal -ge 1048576) { "$([Math]::Round($memTotal/1048576,1)) GB" } else { "$([Math]::Round($memTotal/1024)) MB" }
    if ($memUsedPct -gt 95) { Write-Warn "Memory: $freeStr free of $totalStr ($memUsedPct% used)" }
    else { Write-Ok "Memory: $freeStr free of $totalStr ($memUsedPct% used)" }

    $dataFree = 0
    if ($info['DATA_FREE']) { $dataFree = [int]$info['DATA_FREE'] }
    $dataStr = if ($dataFree -ge 1048576) { "$([Math]::Round($dataFree/1048576,1)) GB" } else { "$([Math]::Round($dataFree/1024)) MB" }
    if ($dataFree -lt 10240) { Write-Warn "Data storage: $dataStr free (low!)" }
    else { Write-Ok "Data storage: $dataStr free" }
}
catch {
    Write-Fail "SSH diagnostics failed: $_"
}

# --- Browser check ---
Write-Section "Browser"
try {
    $browserOut = & python $browserHelper --host $tv 2>&1
    if ($LASTEXITCODE -eq 0) {
        $browserInfo = $browserOut | ConvertFrom-Json
        Write-Ok "Page URL: $($browserInfo.url)"
        Write-Ok "Title: $($browserInfo.title)"
        Write-Ok "State: $($browserInfo.ready)"
    } else {
        Write-Warn "Browser DevTools not responding"
    }
} catch {
    Write-Warn "Could not query browser: $_"
}

# --- Netwatch log ---
if (-not $Brief) {
    Write-Section "Recent Netwatch Log"
    try {
        $logLines = & python $sshHelper --host $tv 'tail -8 /tmp/netwatch.log 2>/dev/null' 2>&1
        if ($LASTEXITCODE -eq 0 -and $logLines) {
            foreach ($line in ($logLines -split "`n")) {
                $line = $line.Trim()
                if ($line) { Write-Host "    $line" -ForegroundColor DarkGray }
            }
        } else { Write-Host "    (no log entries)" -ForegroundColor DarkGray }
    } catch { Write-Warn "Could not read netwatch log" }

    Write-Section "Recent Start Log"
    try {
        $startLog = & python $sshHelper --host $tv 'tail -12 /tmp/start.log 2>/dev/null' 2>&1
        if ($LASTEXITCODE -eq 0 -and $startLog) {
            foreach ($line in ($startLog -split "`n")) {
                $line = $line.Trim()
                if ($line) { Write-Host "    $line" -ForegroundColor DarkGray }
            }
        } else { Write-Host "    (no log entries)" -ForegroundColor DarkGray }
    } catch { Write-Warn "Could not read start log" }
}

Write-Host ""
