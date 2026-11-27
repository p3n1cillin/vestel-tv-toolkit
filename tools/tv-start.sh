#!/bin/sh

# Start the key-only maintenance service and the local launcher.
# This file lives on the TV at /data/codex-ssh/start.sh.

SSH_DIR=/data/codex-ssh
UI_DIR=/data/codex-ui
LOG=/tmp/start.log

log() {
    echo "[$(date +'%Y-%m-%d %H:%M:%S')] $1" >> "$LOG"
}

log "=== start.sh invoked (PID $$) ==="

# Bind the SSH authorized_keys into /root
if ! mount | grep -q " on /root "; then
    mount --bind "$SSH_DIR/root" /root
    if [ $? -eq 0 ]; then
        log "Mounted $SSH_DIR/root onto /root"
    else
        log "ERROR: Failed to mount $SSH_DIR/root onto /root"
        exit 1
    fi
else
    log "/root bind mount already active"
fi

# Start or verify Dropbear SSH
if [ -f "$SSH_DIR/dropbear.pid" ]; then
    SSH_PID=$(cat "$SSH_DIR/dropbear.pid" 2>/dev/null)
else
    SSH_PID=
fi

if [ -n "$SSH_PID" ] && kill -0 "$SSH_PID" 2>/dev/null; then
    log "Dropbear already running (PID $SSH_PID)"
else
    # Check if Dropbear is running or listening without a pidfile
    RUNNING_PID=$(ps | grep dropbear | grep -v grep | sed -e 's/^[ ]*//' | cut -d' ' -f1 | head -1)
    if [ -n "$RUNNING_PID" ] || netstat -lnt 2>/dev/null | grep -q ':2222 '; then
        if [ -n "$RUNNING_PID" ]; then
            echo "$RUNNING_PID" > "$SSH_DIR/dropbear.pid"
            log "Dropbear already running (found PID $RUNNING_PID, updated pidfile)"
        else
            log "Dropbear listening on port 2222"
        fi
    else
        rm -f "$SSH_DIR/dropbear.pid"
        /lib/ld-linux.so.3 "$SSH_DIR/dropbear" \
            -r "$SSH_DIR/dropbear_rsa_host_key" \
            -p 0.0.0.0:2222 \
            -P "$SSH_DIR/dropbear.pid" \
            -s -g -j -k -E
        log "Dropbear launched (PID $(cat "$SSH_DIR/dropbear.pid" 2>/dev/null))"
    fi
fi

# Apply Linux kernel VM & performance optimizations
if [ -w /proc/sys/vm/swappiness ]; then
    echo 0 > /proc/sys/vm/swappiness 2>/dev/null
fi
if [ -w /proc/sys/vm/vfs_cache_pressure ]; then
    echo 50 > /proc/sys/vm/vfs_cache_pressure 2>/dev/null
fi
if [ -w /proc/sys/vm/drop_caches ]; then
    echo 3 > /proc/sys/vm/drop_caches 2>/dev/null
fi
if [ -w /proc/sys/net/ipv4/tcp_fastopen ]; then
    echo 3 > /proc/sys/net/ipv4/tcp_fastopen 2>/dev/null
fi
log "Applied Linux kernel VM optimizations (swappiness=0, cache_pressure=50, drop_caches)"

# Start or verify httpd
if ! netstat -lnt 2>/dev/null | grep -q ':8090 '; then
    if [ -x /data/codex-runtime/busybox ]; then
        nice -n -5 /data/codex-runtime/busybox httpd -p 127.0.0.1:8090 -h "$UI_DIR"
    elif [ -x /data/codex-runtime/bin/busybox ]; then
        nice -n -5 /data/codex-runtime/bin/busybox httpd -p 127.0.0.1:8090 -h "$UI_DIR"
    else
        nice -n -5 busybox httpd -p 127.0.0.1:8090 -h "$UI_DIR"
    fi
    log "httpd launched on 127.0.0.1:8090 (priority -5)"
else
    log "httpd already listening on port 8090"
fi

# Start or verify netwatch
if [ -f "$SSH_DIR/netwatch.pid" ]; then
    NETWATCH_PID=$(cat "$SSH_DIR/netwatch.pid" 2>/dev/null)
else
    NETWATCH_PID=
fi

if [ -z "$NETWATCH_PID" ] || ! kill -0 "$NETWATCH_PID" 2>/dev/null; then
    rm -f "$SSH_DIR/netwatch.pid"
    if [ -f "$SSH_DIR/netwatch.sh" ]; then
        sh "$SSH_DIR/netwatch.sh" >/dev/null 2>&1 &
        echo $! > "$SSH_DIR/netwatch.pid"
        log "Netwatch launched (PID $!)"
    else
        log "WARNING: netwatch.sh not found at $SSH_DIR/netwatch.sh"
    fi
else
    log "Netwatch already running (PID $NETWATCH_PID)"
fi

# Return to the home screen when Back leaves a Fire TV app (needs the paired key).
if [ -f "$SSH_DIR/firetv-watch.sh" ] && [ -s "$SSH_DIR/firetv.adbkey" ]; then
    sh "$SSH_DIR/firetv-watch.sh" </dev/null >/dev/null 2>&1 &
    log "Fire TV watcher launched"
fi

# Show the Signal home screen at power-on instead of the TV's own menu. The
# TV boots fully each time it is switched on, so wait until its middleware
# answers on the command port, then open the page and confirm it is showing.
if [ -x /data/codex-runtime/busybox ]; then
    (
        BB=/data/codex-runtime/busybox
        HOME_URL=http://127.0.0.1:8090/
        cmd() { printf '%s\n' "$1" | $BB nc -w 3 127.0.0.1 1986 2>/dev/null; }
        i=0
        until cmd GETSOURCE | grep -q 'source is'; do
            i=$((i + 1)); [ "$i" -ge 90 ] && exit 0; sleep 1
        done
        # The browser starts about 30 s after power-on. Its page list (DevTools,
        # loopback) is the reliable check; GETURL is empty for a while after boot.
        loaded() { $BB wget -q -T 2 -O - http://127.0.0.1:4725/json 2>/dev/null | grep -q "\"url\": \"$HOME_URL\""; }
        for attempt in 1 2 3 4 5 6 7 8 9 10 11 12; do
            sleep 3
            loaded && { log "Signal home shown at power-on"; exit 0; }
            cmd "OPENURL $HOME_URL" >/dev/null
            sleep 7
            loaded && { log "Signal home shown at power-on (attempt $attempt)"; exit 0; }
        done
        log "WARNING: could not confirm Signal home at power-on"
    ) </dev/null >/dev/null 2>&1 &
fi

# Optional userspace USB-Ethernet bridge. Never register another shell service
# with AppMgr: its registration wait must remain bounded in app.cfg.
if [ -f "$SSH_DIR/usb-ethernet.sh" ] && [ -f "$SSH_DIR/usb-ethernet.enabled" ]; then
    # Keep optional USB initialization out of AppMgr's startup lifetime.
    sh "$SSH_DIR/usb-ethernet.sh" autostart </dev/null >> "$LOG" 2>&1 &
fi

# Post-start health verification
sleep 1
HEALTHY=true

if [ -f "$SSH_DIR/dropbear.pid" ] && kill -0 "$(cat "$SSH_DIR/dropbear.pid")" 2>/dev/null; then
    log "  [OK] Dropbear (PID $(cat "$SSH_DIR/dropbear.pid"))"
elif netstat -lnt 2>/dev/null | grep -q ':2222 '; then
    PID_FOUND=$(ps | grep dropbear | grep -v grep | sed -e 's/^[ ]*//' | cut -d' ' -f1 | head -1)
    [ -n "$PID_FOUND" ] && echo "$PID_FOUND" > "$SSH_DIR/dropbear.pid"
    log "  [OK] Dropbear listening on port 2222 (PID ${PID_FOUND:-active})"
else
    log "  [FAIL] Dropbear is not running"
    HEALTHY=false
fi

if netstat -lnt 2>/dev/null | grep -q ':8090 '; then
    log "  [OK] httpd on port 8090"
else
    log "  [FAIL] httpd is not listening on port 8090"
    HEALTHY=false
fi

if [ -f "$SSH_DIR/netwatch.pid" ] && kill -0 "$(cat "$SSH_DIR/netwatch.pid")" 2>/dev/null; then
    log "  [OK] Netwatch (PID $(cat "$SSH_DIR/netwatch.pid"))"
else
    log "  [FAIL] Netwatch is not running"
    HEALTHY=false
fi

if [ "$HEALTHY" = "true" ]; then
    log "=== All services healthy ==="
else
    log "=== WARNING: Some services failed to start ==="
fi
