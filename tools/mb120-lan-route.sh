#!/bin/sh
# Opt-in router-mode promotion. Never run for the direct PC cable mode.
# Owns only its PPP routes and a temporary Wi-Fi default-route backup.
set -eu
BB=/data/codex-runtime/busybox
STATE=/tmp/mb120-usb-lan.lease
SAVED=/tmp/mb120-usb-lan.wifi-route
PIDFILE=/data/codex-ssh/usb-lan-route.pid
LOG=/tmp/mb120-usb-lan-route.log
IFACE=
GATEWAY=
ACTIVE=0
BACKUP_OWNED=0
log() { printf '%s %s\n' "$(date)" "$*" >> "$LOG"; }
restore() {
    if [ "$ACTIVE" = 1 ]; then
        RESTORED=1
        if [ -s "$SAVED" ]; then
            # Kernel-generated route, never evaluate it as a shell command.
            ROUTE=$(cat "$SAVED")
            if ! $BB ip route add $ROUTE 2>/dev/null; then
                $BB ip route show default | grep -Fxq "$ROUTE" || RESTORED=0
            fi
        fi
        [ -z "$IFACE" ] || $BB ip route del default dev "$IFACE" metric 5 2>/dev/null || true
        if [ "$BACKUP_OWNED" = 1 ] && [ "$RESTORED" = 1 ]; then
            $BB ip route del default via "$WG" dev eth1 metric 200 2>/dev/null || true
            BACKUP_OWNED=0
        fi
        log 'Ethernet preference withdrawn; original Wi-Fi route restored.'
        ACTIVE=0
    fi
}
trap 'restore; rm -f "$PIDFILE"; exit 0' INT TERM
trap restore EXIT
printf '%s\n' "$$" > "$PIDFILE"
while true; do
    if [ ! -s "$STATE" ]; then restore; sleep 3; continue; fi
    NEXT_IF=$(sed -n '1p' "$STATE")
    NEXT_IP=$(sed -n '2p' "$STATE")
    NEXT_GW=$(sed -n '3p' "$STATE")
    case "$NEXT_IF" in ppp[0-9]*) ;; *) restore; sleep 3; continue;; esac
    case "$NEXT_IP$NEXT_GW" in ''|*[!0-9.]*) restore; sleep 3; continue;; esac
    if [ "$NEXT_IF" != "$IFACE" ]; then restore; IFACE=$NEXT_IF; fi
    GATEWAY=$NEXT_GW
    # The exact peer /32 route exists before promotion, allowing a bound probe
    # that cannot accidentally succeed over Wi-Fi. Do not disable Wi-Fi.
    if ! $BB ping -I "$IFACE" -c 1 -W 1 "$GATEWAY" >/dev/null 2>&1; then
        restore; sleep 3; continue
    fi
    if [ "$ACTIVE" = 0 ]; then
        WIFI=$($BB ip route show default | awk '/dev eth1/ && !/metric 200/ {print; exit}')
        if [ -n "$WIFI" ]; then
            # Preserve the original route exactly; refuse an existing metric-200
            # route rather than overwrite a route owned by the factory software.
            if $BB ip route show default | grep -q 'dev eth1.*metric 200'; then
                log 'Reserved Wi-Fi fallback metric is already used; not promoting.'
                sleep 3; continue
            fi
            printf '%s\n' "$WIFI" > "$SAVED"
            WG=$(printf '%s\n' "$WIFI" | awk '{for(i=1;i<=NF;i++) if($i=="via") {print $(i+1); exit}}')
            case "$WG" in ''|*[!0-9.]*) log 'Cannot preserve Wi-Fi gateway safely.'; sleep 3; continue;; esac
            $BB ip route add default via "$WG" dev eth1 metric 200 || { sleep 3; continue; }
            BACKUP_OWNED=1
        else
            : > "$SAVED"
        fi
        if ! $BB ip route add default via "$GATEWAY" dev "$IFACE" metric 5; then
            if [ "$BACKUP_OWNED" = 1 ]; then
                $BB ip route del default via "$WG" dev eth1 metric 200 2>/dev/null || true
                BACKUP_OWNED=0
            fi
            sleep 3; continue
        fi
        ACTIVE=1
        [ -z "$WIFI" ] || $BB ip route del $WIFI
        log "Router Ethernet promoted on $IFACE; Wi-Fi retained as fallback."
    fi
    sleep 3
done
