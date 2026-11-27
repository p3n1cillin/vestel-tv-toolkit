#!/bin/sh
# One-time recovery of the confirmed damaged database, followed by a restart.
set -eu

STAGED=/conf/sqlite_db/settingsDB.recovery-2026-10-03.db
RECOVERY=/data/codex-recovery/2026-10-03
EXPECTED_REPAIR=03048102a978091c65aeb74fae4a1d069621c931e648a70c3ae3a80596fc4b1d
EXPECTED_DAMAGED=e4a4bf8960a107f4a21a6c4a401af45740adfda0f309e5e4c9f18eceb52e5fe9

[ "$(sha256sum "$STAGED" | cut -d' ' -f1)" = "$EXPECTED_REPAIR" ] || exit 1
[ "$(sha256sum /conf/sqlite_db/settingsDB.db | cut -d' ' -f1)" = "$EXPECTED_DAMAGED" ] || exit 1
[ ! -e "$RECOVERY/settingsDB-before.db" ] || exit 1
[ ! -e /conf/sqlite_db/settingsDB.db-journal ] || exit 1

mkdir -p "$RECOVERY"
chmod 700 "$RECOVERY"
cp -p /conf/sqlite_db/settingsDB.db "$RECOVERY/settingsDB-before.db"
cp -p /conf/sqlite_db/settingsDBBackup.db "$RECOVERY/settingsDBBackup-before.db"
cp "$STAGED" "$RECOVERY/settingsDB-repaired.db"
cp "$STAGED" /conf/sqlite_db/settingsDBBackup.recovery-2026-10-03.db
chmod 644 "$STAGED" /conf/sqlite_db/settingsDBBackup.recovery-2026-10-03.db

# Same-filesystem renames keep existing SQLite handles on their original inode.
mv "$STAGED" /conf/sqlite_db/settingsDB.db
mv /conf/sqlite_db/settingsDBBackup.recovery-2026-10-03.db /conf/sqlite_db/settingsDBBackup.db

for CANDIDATE in /data/codex-runtime/ax_usb_nic_diag.ko /data/codex-runtime/ax_usb_nic_poll.ko; do
    if [ -f "$CANDIDATE" ]; then
        mv "$CANDIDATE" "$RECOVERY/"
    fi
done

sync
sha256sum /conf/sqlite_db/settingsDB.db /conf/sqlite_db/settingsDBBackup.db
echo 'Recovery installed; restarting TV without flushing the old open settings database.'
/data/codex-runtime/busybox reboot -f
