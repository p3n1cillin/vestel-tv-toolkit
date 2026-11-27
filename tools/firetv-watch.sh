#!/bin/sh
# Return to the Signal home screen when the user backs out of a Fire TV app.
# Lives on the TV at /data/codex-ssh/firetv-watch.sh; started by start.sh.
#
# Streams the stick's activity-resume events over one ADB connection. When
# Amazon's own home screen comes to the front while the TV is showing the
# stick (CEC active source), the TV browser reopens the Signal home page.

BB=/data/codex-runtime/busybox
ADB=/data/codex-runtime/mb120_adb
KEY=/data/codex-ssh/firetv.adbkey
CONF=/data/codex-ssh/firetv.conf
PIDFILE=/data/codex-ssh/firetv-watch.pid
LOG=/tmp/firetv-watch.log
HOME_URL=http://127.0.0.1:8090/

if [ -f "$PIDFILE" ]; then
    OLD=$(cat "$PIDFILE" 2>/dev/null)
    case "$OLD" in ''|*[!0-9]*) ;; *)
        if [ "$OLD" != "$$" ] && tr '\000' ' ' < "/proc/$OLD/cmdline" 2>/dev/null | grep -q 'firetv-watch.sh'; then
            exit 0
        fi
        ;;
    esac
fi
echo $$ > "$PIDFILE"
trap 'rm -f "$PIDFILE"; exit 0' INT TERM

log() { printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" >> "$LOG"; }

go_home() {
    HOST=$1
    # Only when the TV is actually showing the stick: other inputs stay put.
    if $ADB "$KEY" "$HOST:5555" 10 shell 'dumpsys hdmi_control | grep -m1 mIsActiveSource' 2>/dev/null | grep -q true; then
        printf 'OPENURL %s\n' "$HOME_URL" | $BB nc -w 3 127.0.0.1 1986 >/dev/null 2>&1
        log 'Fire TV home reached; returned to Signal home'
    fi
}

while :; do
    HOST=$(cut -d' ' -f1 "$CONF" 2>/dev/null)
    case "$HOST" in ''|*[!0-9.]*) sleep 60; continue;; esac
    [ -s "$KEY" ] || { sleep 60; continue; }
    # A terminal shell makes logcat line-buffered. -T 1 replays the latest event
    # and the shell echoes the command, so ignore the first 3 seconds.
    START=$(date +%s)
    $ADB "$KEY" "$HOST:5555" 0 shell '--pty logcat -b events -v raw -T 1 -s am_on_resume_called' 2>/dev/null |
        while read -r LINE; do
            [ $(( $(date +%s) - START )) -ge 3 ] || continue
            case "$LINE" in *com.amazon.tv.launcher*) go_home "$HOST" ;; esac
        done
    # Stick asleep, rebooted or moved address: retry quietly.
    sleep 15
    # Truncate the log occasionally.
    [ "$($BB stat -c %s "$LOG" 2>/dev/null || echo 0)" -gt 65536 ] && : > "$LOG"
done
