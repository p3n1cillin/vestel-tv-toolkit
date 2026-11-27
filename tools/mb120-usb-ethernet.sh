#!/bin/sh
# Userspace-only direct PC link. No kernel modules or default-route changes.
set -eu
BASE=/data/codex-ssh
DRIVER=/data/codex-runtime/mb120_ecm
PIDFILE=$BASE/usb-ethernet.pid
CONFIG=$BASE/usb-ethernet.addresses
MODE=$BASE/usb-ethernet.mode
ENABLED=$BASE/usb-ethernet.enabled
LOG=/tmp/mb120-usb-ethernet.log
SELF=$BASE/usb-ethernet.sh
BB=/data/codex-runtime/busybox
SUPERVISOR_PIDFILE=$BASE/usb-ethernet-supervisor.pid
ROUTE_PIDFILE=$BASE/usb-lan-route.pid
SUPERVISOR_LOG=/tmp/mb120-usb-ethernet-supervisor.log
STATS=/tmp/mb120-usb-ethernet.stats

running() {
    [ -f "$PIDFILE" ] || return 1
    PID=$(cat "$PIDFILE")
    case "$PID" in ''|*[!0-9]*) return 1;; esac
    kill -0 "$PID" 2>/dev/null || return 1
    CMD=$(tr '\000' ' ' < "/proc/$PID/cmdline")
    case "$CMD" in "$DRIVER --bridge "*|"$DRIVER --lan "*) return 0;; *) return 1;; esac
}

# Restart watchdog; only ever runs while the boot marker exists.
supervisor_running() {
    [ -f "$SUPERVISOR_PIDFILE" ] || return 1
    SPID=$(cat "$SUPERVISOR_PIDFILE" 2>/dev/null) || return 1
    case "$SPID" in ''|*[!0-9]*) return 1;; esac
    kill -0 "$SPID" 2>/dev/null || return 1
    SCMD=$(tr '\000' ' ' < "/proc/$SPID/cmdline" 2>/dev/null || true)
    case "$SCMD" in *"usb-ethernet.sh supervise "*) return 0;; *) return 1;; esac
}

stop_supervisor() {
    if supervisor_running && [ "$SPID" != "$$" ]; then
        kill -TERM "$SPID" 2>/dev/null || true
        for TRY in 1 2 3 4 5; do
            supervisor_running || break
            sleep 1
        done
        if supervisor_running; then echo 'Watchdog has not stopped; no force kill attempted.' >&2; return 1; fi
    fi
    rm -f "$SUPERVISOR_PIDFILE"
}

launch_supervisor() {
    supervisor_running && return 0
    MB120_USB_AUTO=1 $BB nohup sh "$SELF" supervise </dev/null >/dev/null 2>&1 &
}

route_running() {
    [ -f "$ROUTE_PIDFILE" ] || return 1
    RPID=$(cat "$ROUTE_PIDFILE" 2>/dev/null) || return 1
    case "$RPID" in ''|*[!0-9]*) return 1;; esac
    kill -0 "$RPID" 2>/dev/null || return 1
    RCMD=$(tr '\000' ' ' < "/proc/$RPID/cmdline" 2>/dev/null || true)
    case "$RCMD" in *'sh /data/codex-ssh/lan-route.sh'*) return 0;; *) return 1;; esac
}

device_path() {
    for DEV in /sys/bus/usb/devices/*; do
        [ -f "$DEV/idVendor" ] && [ -f "$DEV/idProduct" ] || continue
        [ "$(cat "$DEV/idVendor")" = 0b95 ] || continue
        [ "$(cat "$DEV/idProduct")" = 1790 ] || continue
        [ "$(cat "$DEV/bcdDevice")" = 0200 ] || continue
        BUS=$(cat "$DEV/busnum")
        NUM=$(cat "$DEV/devnum")
        case "$BUS$NUM" in ''|*[!0-9]*) echo 'Invalid USB bus/device numbers.' >&2; return 1;; esac
        [ "$BUS" -ge 1 ] && [ "$BUS" -le 255 ] && [ "$NUM" -ge 1 ] && [ "$NUM" -le 127 ] || return 1
        STANDARD=$(printf '/dev/bus/usb/%03d/%03d' "$BUS" "$NUM")
        if [ -c "$STANDARD" ]; then
            printf '%s\n' "$STANDARD"
        else
            # This factory hotplug setup omits nodes for unsupported USB classes.
            # Create only the USB identity checked above, under our private runtime.
            NODE=/data/codex-runtime/usbfs-$BUS-$NUM
            MINOR=$(( (BUS - 1) * 128 + NUM - 1 ))
            if [ ! -e "$NODE" ]; then
                /data/codex-runtime/busybox mknod "$NODE" c 189 "$MINOR"
                chmod 600 "$NODE"
            fi
            [ -c "$NODE" ] || { echo 'Private USB path is not a device node.' >&2; return 1; }
            EXPECTED=$(printf 'bd:%x' "$MINOR")
            ACTUAL=$(/data/codex-runtime/busybox stat -c '%t:%T' "$NODE")
            [ "$ACTUAL" = "$EXPECTED" ] || { echo 'Private USB device number mismatch.' >&2; return 1; }
            printf '%s\n' "$NODE"
        fi
        return 0
    done
    echo 'ASIX 0b95:1790 revision 0200 adapter is not attached.' >&2
    return 1
}

case "${1:-status}" in
    start-lan)
        if running; then echo 'Stop the current cable mode before switching modes.' >&2; exit 1; fi
        [ -x "$DRIVER" ] && [ -f "$BASE/lan-route.sh" ] || { echo 'Router-mode components missing.' >&2; exit 1; }
        DEVICE=$(device_path)
        # A direct-mode boot marker must never implicitly enable untested LAN mode.
        # Boot/watchdog restarts keep it: `enable` already required a valid lease.
        [ "${MB120_USB_AUTO:-0}" = 1 ] || rm -f "$ENABLED"
        $BB nohup "$DRIVER" --lan "$DEVICE" </dev/null >"$LOG" 2>&1 &
        printf '%s\n' "$!" > "$PIDFILE"
        sleep 2
        running || { cat "$LOG" >&2; exit 1; }
        printf 'lan\n' > "$MODE"
        # One route helper only; it outlives driver restarts and follows the lease file.
        route_running || $BB nohup sh "$BASE/lan-route.sh" </dev/null >/dev/null 2>&1 &
        echo 'Router mode started. Wi-Fi stays primary until a valid router lease and cable gateway probe pass.'
        ;;
    start)
        if running; then echo "USB Ethernet already running (PID $PID)."; exit 0; fi
        [ -x "$DRIVER" ] || { echo 'Userspace driver is missing.' >&2; exit 1; }
        if [ "$#" = 3 ]; then
            LOCAL=$2
            PEER=$3
            case "$LOCAL$PEER" in *[!0-9.]*|'') echo 'Invalid address characters.' >&2; exit 1;; esac
            printf '%s\n%s\n' "$LOCAL" "$PEER" > "$CONFIG.next"
            mv "$CONFIG.next" "$CONFIG"
        else
            [ "$#" = 1 ] && [ -f "$CONFIG" ] || { echo 'Provide TV and PC link addresses.' >&2; exit 1; }
            LOCAL=$(head -1 "$CONFIG")
            PEER=$(tail -1 "$CONFIG")
        fi
        DEVICE=$(device_path)
        $BB nohup "$DRIVER" --bridge "$DEVICE" 0 "$LOCAL" "$PEER" \
            </dev/null >"$LOG" 2>&1 &
        printf '%s\n' "$!" > "$PIDFILE"
        sleep 2
        running || { cat "$LOG" >&2; exit 1; }
        printf 'direct\n' > "$MODE"
        echo "USB Ethernet started: TV $LOCAL, PC $PEER (PID $PID)."
        ;;
    stop)
        # Stop the watchdog first so it cannot restart the bridge underneath us.
        stop_supervisor || exit 1
        if [ -f "$BASE/usb-lan-route.pid" ]; then
            RP=$(cat "$BASE/usb-lan-route.pid")
            case "$RP" in ''|*[!0-9]*) ;; *)
                RC=$(tr '\000' ' ' < "/proc/$RP/cmdline" 2>/dev/null || true)
                case "$RC" in *'sh /data/codex-ssh/lan-route.sh '*) kill -TERM "$RP" 2>/dev/null || true; sleep 4;; esac
                ;;
            esac
        fi
        if running; then
            kill -TERM "$PID"
            for TRY in 1 2 3 4 5 6 7 8 9 10; do
                running || break
                sleep 1
            done
            if running; then echo 'Driver has not stopped; no force kill attempted.' >&2; exit 1; fi
        fi
        rm -f "$PIDFILE"
        echo 'USB Ethernet stopped; Wi-Fi and its route were not changed.'
        ;;
    enable)
        [ -f "$CONFIG" ] && [ -x "$DRIVER" ] || { echo 'Start and verify the link before enabling boot startup.' >&2; exit 1; }
        if [ -f "$MODE" ] && [ "$(cat "$MODE")" = lan ]; then
            [ -s /tmp/mb120-usb-lan.lease ] || { echo 'Router DHCP has not passed. Boot mode not enabled.' >&2; exit 1; }
        fi
        : > "$ENABLED"
        launch_supervisor
        echo 'USB Ethernet will be started at boot and restarted by its watchdog if it exits.'
        ;;
    disable)
        rm -f "$ENABLED"
        stop_supervisor || exit 1
        echo 'USB Ethernet boot startup and watchdog disabled; current session was not stopped.'
        ;;
    autostart)
        [ -f "$ENABLED" ] || exit 0
        SUBCOMMAND=start
        if [ -f "$MODE" ] && [ "$(cat "$MODE")" = lan ]; then SUBCOMMAND=start-lan; fi
        # USB enumeration/hotplug may still be completing at early boot.
        STARTED=1
        for TRY in 1 2 3 4 5 6 7 8 9 10; do
            if MB120_USB_AUTO=1 sh "$SELF" "$SUBCOMMAND"; then STARTED=0; break; fi
            sleep 2
        done
        # The watchdog keeps retrying with backoff even if early boot failed.
        launch_supervisor
        [ "$STARTED" = 0 ] || echo 'USB Ethernet unavailable for now; watchdog will retry. Wi-Fi was not changed.' >&2
        exit "$STARTED"
        ;;
    supervise)
        [ -f "$ENABLED" ] || exit 0
        if supervisor_running && [ "$SPID" != "$$" ]; then exit 0; fi
        printf '%s\n' "$$" > "$SUPERVISOR_PIDFILE"
        trap 'rm -f "$SUPERVISOR_PIDFILE"; exit 0' INT TERM
        DELAY=10
        while [ -f "$ENABLED" ]; do
            if running; then
                DELAY=10
            else
                SUBCOMMAND=start
                if [ -f "$MODE" ] && [ "$(cat "$MODE")" = lan ]; then SUBCOMMAND=start-lan; fi
                printf '%s bridge not running; restarting (%s)\n' "$(date)" "$SUBCOMMAND" >> "$SUPERVISOR_LOG"
                if MB120_USB_AUTO=1 sh "$SELF" "$SUBCOMMAND" >> "$SUPERVISOR_LOG" 2>&1; then
                    DELAY=10
                else
                    DELAY=$((DELAY * 2))
                    [ "$DELAY" -le 60 ] || DELAY=60
                fi
            fi
            # Background sleep + wait lets TERM interrupt the delay promptly.
            sleep "$DELAY" &
            wait $! || true
        done
        rm -f "$SUPERVISOR_PIDFILE"
        ;;
    status)
        if supervisor_running; then echo "Restart watchdog running (PID $SPID)."; else echo 'Restart watchdog not running.'; fi
        if route_running; then echo "Router route helper running (PID $RPID)."; fi
        if running; then
            echo "USB Ethernet process running (PID $PID)."
            [ ! -f "$CONFIG" ] || cat "$CONFIG"
            [ ! -f "$STATS" ] || cat "$STATS"
            tail -8 "$LOG"
        else
            echo 'USB Ethernet is not running.'
            exit 1
        fi
        ;;
    *) echo 'Usage: usb-ethernet.sh start [TV_IP PC_IP] | start-lan | stop | status | enable | disable | autostart | supervise' >&2; exit 2;;
esac
