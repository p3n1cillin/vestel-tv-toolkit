#!/bin/sh

# Persistent Wi-Fi and network supervisor for Vestel MB120
# Runs in the background on the TV to ensure Wi-Fi reconnects after standby/reboot.

export PATH=/data/codex-runtime/bin:/sbin:/bin:/usr/sbin:/usr/bin:$PATH

SSH_DIR=/data/codex-ssh
UI_DIR=/data/codex-ui
RUNTIME_BIN=/data/codex-runtime/busybox
LOG=/tmp/netwatch.log
CYCLE=0

log() {
    echo "[$(date +'%Y-%m-%d %H:%M:%S')] $1" >> "$LOG"
}

# Clean up stale PID files before writing our own
if [ -f "$SSH_DIR/netwatch.pid" ]; then
    OLD_PID=$(cat "$SSH_DIR/netwatch.pid" 2>/dev/null)
    if [ -n "$OLD_PID" ] && [ "$OLD_PID" != "$$" ] && kill -0 "$OLD_PID" 2>/dev/null; then
        log "Another netwatch (PID $OLD_PID) is already running, exiting."
        exit 0
    fi
    rm -f "$SSH_DIR/netwatch.pid"
fi
echo $$ > "$SSH_DIR/netwatch.pid"

log "netwatch daemon started (PID $$)"

while true; do
    IFACE="eth1"
    IP=$(/sbin/ifconfig eth1 2>/dev/null | grep 'inet addr' | cut -d: -f2 | cut -d' ' -f1)
    if [ -z "$IP" ]; then
        ETH0_IP=$(/sbin/ifconfig eth0 2>/dev/null | grep 'inet addr' | cut -d: -f2 | cut -d' ' -f1)
        if [ -n "$ETH0_IP" ]; then
            IFACE="eth0"
            IP="$ETH0_IP"
        fi
    fi
    # Monitor the selected factory interface only, not the USB gateway. Multiple
    # defaults are intentional when router Ethernet has a Wi-Fi fallback.
    GATEWAY=$(/sbin/route -n 2>/dev/null | awk -v iface="$IFACE" '$1 == "0.0.0.0" && $8 == iface {print $2; exit}')

    NEED_DHCP=0

    if [ -z "$IP" ]; then
        NEED_DHCP=1
        log "$IFACE has no IPv4 address"
    elif [ -n "$GATEWAY" ]; then
        if ! ping -I "$IFACE" -c 1 -W 1 "$GATEWAY" >/dev/null 2>&1; then
            if ! ping -I "$IFACE" -c 1 -W 1 "$GATEWAY" >/dev/null 2>&1; then
                NEED_DHCP=1
                log "Gateway $GATEWAY unreachable from $IP on $IFACE"
            fi
        fi
    fi

    if [ "$NEED_DHCP" -eq 1 ]; then
        log "Attempting DHCP renewal on $IFACE..."
        /sbin/ifconfig "$IFACE" up 2>/dev/null
        if [ -x "$RUNTIME_BIN" ]; then
            $RUNTIME_BIN udhcpc -i "$IFACE" -s /etc/udhcpc/default.script -n -q -t 4 -T 2
        else
            /sbin/udhcpc -i "$IFACE" -s /etc/udhcpc/default.script -n -q -t 4 -T 2
        fi
        NEW_IP=$(/sbin/ifconfig "$IFACE" 2>/dev/null | grep 'inet addr' | cut -d: -f2 | cut -d' ' -f1)
        log "DHCP finished. Current IP: ${NEW_IP:-none} on $IFACE"

        # Verify DNS is functional after DHCP
        if [ ! -s /etc/resolv.conf ] || ! grep -q 'nameserver' /etc/resolv.conf 2>/dev/null; then
            log "No DNS nameserver found, writing fallback resolv.conf"
            echo "nameserver 1.1.1.1" > /etc/resolv.conf
        fi
    fi

    # Ensure Dropbear is running
    if ! netstat -lnt 2>/dev/null | grep -q ':2222 '; then
        log "Dropbear not detected on port 2222, restarting..."
        /lib/ld-linux.so.3 "$SSH_DIR/dropbear" \
            -r "$SSH_DIR/dropbear_rsa_host_key" \
            -p 0.0.0.0:2222 \
            -P "$SSH_DIR/dropbear.pid" \
            -s -g -j -k -E 2>/dev/null
    fi

    # Ensure httpd is running
    if ! netstat -lnt 2>/dev/null | grep -q ':8090 '; then
        log "httpd not detected on port 8090, restarting..."
        if [ -x "$RUNTIME_BIN" ]; then
            $RUNTIME_BIN httpd -p 127.0.0.1:8090 -h "$UI_DIR"
        else
            busybox httpd -p 127.0.0.1:8090 -h "$UI_DIR"
        fi
    fi

    # Log rotation: every ~10 minutes (100 cycles at 6s), trim to last 100 lines
    CYCLE=$((CYCLE + 1))
    if [ "$CYCLE" -ge 100 ]; then
        CYCLE=0
        if [ -f "$LOG" ]; then
            LINES=$(wc -l < "$LOG" 2>/dev/null)
            if [ "${LINES:-0}" -gt 100 ]; then
                tail -n 100 "$LOG" > "${LOG}.tmp" && mv "${LOG}.tmp" "$LOG"
                log "Log rotated (was $LINES lines)"
            fi
        fi
    fi

    sleep 6
done
