[CmdletBinding()]
param(
    [switch]$UIOnly,
    [string]$MaintenanceHost = ''
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$sshHelper = Join-Path $PSScriptRoot 'mb120_ssh.py'

function Invoke-TvSsh {
    param([Parameter(ValueFromRemainingArguments)] [string[]]$Arguments)
    $extra = @()
    if ($MaintenanceHost) { $extra = @('--host', $MaintenanceHost) }
    & python $sshHelper @extra @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "TV command failed with exit code $LASTEXITCODE."
    }
}

Invoke-TvSsh 'mkdir -p /data/codex-ui/cgi-bin; chmod 755 /data/codex-ui /data/codex-ui/cgi-bin'
$index = Join-Path $projectRoot 'dist\index.html'
$status = Join-Path $projectRoot 'tv-root\cgi-bin\status'
$indexHash = (Get-FileHash -LiteralPath $index -Algorithm SHA256).Hash.ToLowerInvariant()
$statusHash = (Get-FileHash -LiteralPath $status -Algorithm SHA256).Hash.ToLowerInvariant()
$action = Join-Path $projectRoot 'tv-root\cgi-bin\action'
$actionHash = (Get-FileHash -LiteralPath $action -Algorithm SHA256).Hash.ToLowerInvariant()
$firetv = Join-Path $projectRoot 'tv-root\cgi-bin\firetv'
$firetvHash = (Get-FileHash -LiteralPath $firetv -Algorithm SHA256).Hash.ToLowerInvariant()
$backupTag = 'launcher-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')
# Stage outside the public document root so CGI source cannot be served during
# upload. Verify both files before making either live. Keep recoverable copies.
Invoke-TvSsh --upload $index /data/codex-ssh/launcher-index.next
Invoke-TvSsh --upload $status /data/codex-ssh/launcher-status.next
Invoke-TvSsh --upload $action /data/codex-ssh/launcher-action.next
Invoke-TvSsh --upload $firetv /data/codex-ssh/launcher-firetv.next
$publish = @'
set -eu
BB=/data/codex-runtime/busybox
[ "$($BB sha256sum /data/codex-ssh/launcher-index.next | cut -d' ' -f1)" = '__INDEX_HASH__' ]
[ "$($BB sha256sum /data/codex-ssh/launcher-status.next | cut -d' ' -f1)" = '__STATUS_HASH__' ]
[ "$($BB sha256sum /data/codex-ssh/launcher-action.next | cut -d' ' -f1)" = '__ACTION_HASH__' ]
sh -n /data/codex-ssh/launcher-status.next
sh -n /data/codex-ssh/launcher-action.next
[ "$($BB sha256sum /data/codex-ssh/launcher-firetv.next | cut -d' ' -f1)" = '__FIRETV_HASH__' ]
sh -n /data/codex-ssh/launcher-firetv.next
BACKUP=/data/codex-recovery/__BACKUP__
mkdir -p "$BACKUP"
[ ! -f /data/codex-ui/index.html ] || cp -p /data/codex-ui/index.html "$BACKUP/index.html"
[ ! -f /data/codex-ui/cgi-bin/status ] || cp -p /data/codex-ui/cgi-bin/status "$BACKUP/status"
[ ! -f /data/codex-ui/cgi-bin/action ] || cp -p /data/codex-ui/cgi-bin/action "$BACKUP/action"
[ ! -f /data/codex-ui/cgi-bin/firetv ] || cp -p /data/codex-ui/cgi-bin/firetv "$BACKUP/firetv"
chmod 700 /data/codex-ssh/launcher-status.next /data/codex-ssh/launcher-action.next /data/codex-ssh/launcher-firetv.next
chmod 644 /data/codex-ssh/launcher-index.next
mv /data/codex-ssh/launcher-status.next /data/codex-ui/cgi-bin/status
mv /data/codex-ssh/launcher-action.next /data/codex-ui/cgi-bin/action
mv /data/codex-ssh/launcher-firetv.next /data/codex-ui/cgi-bin/firetv
mv /data/codex-ssh/launcher-index.next /data/codex-ui/index.html
$BB sha256sum /data/codex-ui/index.html /data/codex-ui/cgi-bin/status /data/codex-ui/cgi-bin/action /data/codex-ui/cgi-bin/firetv
echo "Launcher backup: $BACKUP"
'@
# App banners (dist/logos, from Update-MB120AppLogos.py): one archive, swapped in whole.
$logoDir = Join-Path $projectRoot 'dist\logos'
if (Test-Path -LiteralPath $logoDir) {
    $logoTar = Join-Path $projectRoot '.runtime-cache\logos.tar'
    New-Item -ItemType Directory -Force (Split-Path $logoTar) | Out-Null
    & python -c "import sys,tarfile,os; t=tarfile.open(sys.argv[2],'w'); [t.add(os.path.join(sys.argv[1],f),arcname=f) for f in sorted(os.listdir(sys.argv[1])) if f.endswith('.jpg')]; t.close()" $logoDir $logoTar
    if ($LASTEXITCODE -ne 0) { throw 'Could not package the app logos.' }
    $logoHash = (Get-FileHash -LiteralPath $logoTar -Algorithm SHA256).Hash.ToLowerInvariant()
    Invoke-TvSsh --upload $logoTar /data/codex-ssh/launcher-logos.tar
    Invoke-TvSsh -c ("set -eu; BB=/data/codex-runtime/busybox; [ `"`$(`$BB sha256sum /data/codex-ssh/launcher-logos.tar | cut -d' ' -f1)`" = '$logoHash' ]; " +
        "rm -rf /data/codex-ui/logos.next; mkdir /data/codex-ui/logos.next; `$BB tar -xf /data/codex-ssh/launcher-logos.tar -C /data/codex-ui/logos.next; " +
        "chmod 755 /data/codex-ui/logos.next; chmod 644 /data/codex-ui/logos.next/*; rm -rf /data/codex-ui/logos.old; " +
        "[ ! -d /data/codex-ui/logos ] || mv /data/codex-ui/logos /data/codex-ui/logos.old; mv /data/codex-ui/logos.next /data/codex-ui/logos; " +
        "rm -rf /data/codex-ui/logos.old /data/codex-ssh/launcher-logos.tar; echo `"`$(ls /data/codex-ui/logos | wc -l) app logos`"")
}
Invoke-TvSsh -c ($publish.Replace('__INDEX_HASH__', $indexHash).Replace('__STATUS_HASH__', $statusHash).Replace('__ACTION_HASH__', $actionHash).Replace('__FIRETV_HASH__', $firetvHash).Replace('__BACKUP__', $backupTag))
# The TV browser caches the home page heuristically; clear its HTTP cache and
# reload so the new version actually shows. Best effort: storage is untouched.
$browserArgs = @('--refresh')
if ($MaintenanceHost) { $browserArgs += @('--host', $MaintenanceHost) }
& python (Join-Path $PSScriptRoot 'mb120_browser.py') @browserArgs | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Warning 'Could not refresh the TV browser; press Internet on the remote to reload.' }
if ($UIOnly) {
    Write-Host 'Home screen updated without restarting the TV, browser, network, or maintenance services.'
    return
}
Invoke-TvSsh --upload (Join-Path $projectRoot 'firmware\starturl.txt') /conf/browser/starturl.txt
Invoke-TvSsh --upload (Join-Path $PSScriptRoot 'tv-start.sh') /data/codex-ssh/start.sh
Invoke-TvSsh --upload (Join-Path $PSScriptRoot 'netwatch.sh') /data/codex-ssh/netwatch.sh
Invoke-TvSsh --upload (Join-Path $PSScriptRoot 'firetv-watch.sh') /data/codex-ssh/firetv-watch.sh
Invoke-TvSsh 'chmod 700 /data/codex-ssh/start.sh /data/codex-ssh/netwatch.sh /data/codex-ssh/firetv-watch.sh /data/codex-ui/cgi-bin/status /data/codex-ui/cgi-bin/action; chmod 660 /conf/browser/starturl.txt; chown root:1001 /conf/browser/starturl.txt 2>/dev/null; sh /data/codex-ssh/start.sh; sha256sum /data/codex-ui/index.html'

Write-Host 'Launcher deployed to the TV.'
Write-Host 'Press the Internet button on the TV remote to open it.'
