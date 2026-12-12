#!/bin/sh
# Keeps the Signal home screen and the Fire TV Stick out of each other's way.
# Lives on the TV at /data/codex-ssh/firetv-watch.sh; started by start.sh.
#
# Streams the stick's activity events over one ADB connection and tells two
# cases apart (both bring Amazon's home screen to the front):
#   Home on the Fire remote   Android delivers a new HOME intent to Amazon's
#                             launcher (am_new_intent). The user wants the Fire
#                             TV: close the browser and show HDMI 4.
#   Back out of an app        the launcher just resumes. If the app was opened
#                             from Signal (flag left by cgi-bin/firetv), go back
#                             to Signal; if Signal is on screen, re-park the stick
#                             so its autoplaying home screen is not heard.

BB=/data/codex-runtime/busybox
ADB=/data/codex-runtime/mb120_adb
KEY=/data/codex-ssh/firetv.adbkey
CONF=/data/codex-ssh/firetv.conf
PIDFILE=/data/codex-ssh/firetv-watch.pid
LOG=/tmp/firetv-watch.log
FROM_SIGNAL=/tmp/firetv-from-signal
HOME_URL=http://127.0.0.1:8090/
HDMI_INDEX=10
PARK='com.amazon.ftv.screensaver/androidx.test.core.app.InstrumentationActivityInvoker$EmptyActivity'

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
cmd() { printf '%s\n' "$1" | $BB nc -w 3 127.0.0.1 1986 >/dev/null 2>&1; }
signal_shown() { $BB wget -q -T 2 -O - http://127.0.0.1:4725/json 2>/dev/null | grep -q "\"url\": \"$HOME_URL\""; }
stick() { $ADB "$KEY" "$1:5555" 10 shell "$2" 2>/dev/null; }

fire_home() {
    # Home on the Fire remote: hand the screen to the stick.
    rm -f "$FROM_SIGNAL"
    cmd "SELECTSOURCE $HDMI_INDEX"
    if $BB pidof opera_omi >/dev/null 2>&1; then
        killall opera_omi 2>/dev/null
        log 'Fire TV Home pressed; closed the browser and showed HDMI 4'
    fi
}

backed_out() {
    HOST=$1
    if signal_shown; then
        # The stick was woken behind the home page: keep it quiet.
        stick "$HOST" "am start -n '$PARK'" >/dev/null
        log 'Fire TV home behind Signal; parked the stick'
    elif [ -f "$FROM_SIGNAL" ]; then
        rm -f "$FROM_SIGNAL"
        # Only when the TV is actually showing the stick: other inputs stay put.
        if stick "$HOST" 'dumpsys hdmi_control | grep -m1 mIsActiveSource' | grep -q true; then
            cmd "OPENURL $HOME_URL"
            log 'Back from a Fire TV app opened in Signal; returned to Signal home'
        fi
    fi
}

while :; do
    HOST=$(cut -d' ' -f1 "$CONF" 2>/dev/null)
    case "$HOST" in ''|*[!0-9.]*) sleep 60; continue;; esac
    [ -s "$KEY" ] || { sleep 60; continue; }
    # A terminal shell makes logcat line-buffered. -T 1 replays the latest event
    # and the shell echoes the command, so ignore the first 3 seconds.
    START=$(date +%s)
    HOME_AT=0
    $ADB "$KEY" "$HOST:5555" 0 shell '--pty logcat -b events -v tag -T 1 -s am_new_intent am_on_resume_called' 2>/dev/null |
        while read -r LINE; do
            NOW=$(date +%s)
            [ $(( NOW - START )) -ge 3 ] || continue
            case "$LINE" in
                *am_new_intent*com.amazon.tv.launcher/*)
                    HOME_AT=$NOW
                    fire_home
                    ;;
                *am_on_resume_called*com.amazon.tv.launcher.*)
                    # The resume that follows a HOME intent is not a Back.
                    [ $(( NOW - HOME_AT )) -le 3 ] || backed_out "$HOST"
                    ;;
            esac
        done
    # Stick asleep, rebooted or moved address: retry quietly.
    sleep 15
    # Truncate the log occasionally.
    [ "$($BB stat -c %s "$LOG" 2>/dev/null || echo 0)" -gt 65536 ] && : > "$LOG"
done
