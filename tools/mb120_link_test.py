"""Measure raw TCP throughput over the TV's USB Ethernet link.

Starts a bounded busybox nc listener on the TV through the pinned-key SSH
helper, then streams from/to it over the cable from this PC. Plain TCP avoids
measuring the TV's legacy SSH cipher instead of the link itself.

    python tools/mb120_link_test.py --tv 169.254.62.61 --source 169.254.62.60
"""

from __future__ import annotations

import argparse
import hashlib
import os
import socket
import subprocess
import sys
import time
from pathlib import Path

HELPER = Path(__file__).with_name("mb120_ssh.py")
BB = "/data/codex-runtime/busybox"


def tv(command: str, ssh_host: str | None) -> str:
    args = [sys.executable, str(HELPER)]
    if ssh_host:
        args += ["--host", ssh_host]
    done = subprocess.run(args + [command], capture_output=True, text=True, timeout=90)
    if done.returncode:
        raise RuntimeError(done.stderr.strip() or done.stdout.strip())
    return done.stdout.strip()


def connect(args: argparse.Namespace, port: int) -> socket.socket:
    deadline = time.monotonic() + 8
    while True:
        try:
            return socket.create_connection((args.tv, port), timeout=15, source_address=(args.source, 0))
        except OSError:
            if time.monotonic() > deadline:
                raise
            time.sleep(0.3)


def download(args: argparse.Namespace) -> float:
    size = args.mib * 1048576
    # The TV has no /dev/zero; stage random data in RAM (tmpfs) once and hash it.
    expected = tv(
        f"F=/tmp/link-test.bin; [ \"$({BB} stat -c %s $F 2>/dev/null)\" = {size} ] || "
        f"{BB} head -c {size} /dev/urandom > $F; {BB} sha256sum $F | cut -d' ' -f1; "
        f"nohup sh -c '{BB} nc -l -p {args.port} < /tmp/link-test.bin' >/dev/null 2>&1 &",
        args.ssh_host,
    ).splitlines()[-1]
    sock = connect(args, args.port)
    digest, got, start = hashlib.sha256(), 0, time.monotonic()
    while got < size:
        chunk = sock.recv(262144)
        if not chunk:
            break
        digest.update(chunk)
        got += len(chunk)
    elapsed = time.monotonic() - start
    sock.close()
    if got != size or digest.hexdigest() != expected:
        raise RuntimeError(f"download mismatch: {got} of {size} bytes, checksum ok={digest.hexdigest() == expected}")
    return size / 1048576 / elapsed


def upload(args: argparse.Namespace) -> float:
    size, port = args.mib * 1048576, args.port + 1
    payload = os.urandom(size)
    tv(f"rm -f /tmp/link-test.sum; nohup sh -c '{BB} nc -l -p {port} | {BB} sha256sum > /tmp/link-test.sum' >/dev/null 2>&1 &", args.ssh_host)
    sock = connect(args, port)
    start = time.monotonic()
    view = memoryview(payload)
    for offset in range(0, size, 65536):
        sock.sendall(view[offset:offset + 65536])
    sock.shutdown(socket.SHUT_WR)
    sock.settimeout(30)
    try:
        sock.recv(1)
    except OSError:
        pass
    elapsed = time.monotonic() - start
    sock.close()
    received = ""
    for _ in range(20):
        received = tv("cat /tmp/link-test.sum 2>/dev/null | cut -d' ' -f1", args.ssh_host)
        if received:
            break
        time.sleep(0.5)
    if received != hashlib.sha256(payload).hexdigest():
        raise RuntimeError("TV received data with a different SHA-256")
    return size / 1048576 / elapsed


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--tv", default="169.254.62.61", help="TV address on the cable")
    parser.add_argument("--source", default="169.254.62.60", help="this PC's address on the cable")
    parser.add_argument("--ssh-host", help="address used for the control SSH (default: discover over Wi-Fi)")
    parser.add_argument("--mib", type=int, default=16)
    parser.add_argument("--port", type=int, default=5701)
    args = parser.parse_args()
    down = download(args)
    print(f"TV -> PC: {down:.2f} MiB/s ({down * 8.388608:.1f} Mbit/s) over {args.mib} MiB, SHA-256 verified")
    up = upload(args)
    print(f"PC -> TV: {up:.2f} MiB/s ({up * 8.388608:.1f} Mbit/s) over {args.mib} MiB, SHA-256 verified")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
