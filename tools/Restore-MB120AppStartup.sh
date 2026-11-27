#!/bin/sh
# One-use repair for the recorded 3 October 2026 AppMgr startup deadlock.
# Run only after uploading the checked staged configuration named below.
set -eu

BB=/data/codex-runtime/busybox
ACTIVE=/conf/Customer/app.cfg
STAGED=/conf/Customer/app.cfg.recovery-2026-10-03
BACKUP=/data/codex-recovery/2026-10-03/app.cfg-before-bounded-startup

EXPECTED_SOURCE=7e09608b2ff6c177a55295104ce330791fee2f73520d884ea8d092ae4014bde8
EXPECTED_STAGED=73120a4fc06e4c3d8f6b4d17424ded846b9ef317db16b0c75830b5aafe387150

[ "$(sha256sum "$ACTIVE" | cut -d ' ' -f 1)" = "$EXPECTED_SOURCE" ]
[ "$(sha256sum "$STAGED" | cut -d ' ' -f 1)" = "$EXPECTED_STAGED" ]
[ ! -e "$BACKUP" ]
cp -p "$ACTIVE" "$BACKUP"
chown 0:1001 "$STAGED"
chmod 644 "$STAGED"
mv "$STAGED" "$ACTIVE"
sync
echo 'Startup timeout repaired and original saved; restarting TV.'
"$BB" reboot -f
