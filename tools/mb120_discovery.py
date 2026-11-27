"""Find the TV by its Wi-Fi MAC (tv_mac in tv.config.json), even after a DHCP change."""

from __future__ import annotations

import argparse
import concurrent.futures
import os
import re
import socket
import subprocess
import sys

import tv_config

TV_MAC = str(tv_config.get("tv_mac", "")).lower().replace("-", ":")
RECENT_ADDRESSES = tuple(tv_config.get("recent_addresses", []) or ())
SUBNET = str(tv_config.get("subnet", "192.168.0"))


def tv_addresses(arp_text: str) -> list[str]:
    """Accept only complete ARP entries whose MAC matches the TV exactly."""
    addresses = []
    for address, mac in re.findall(
        r"^\s*(\d{1,3}(?:\.\d{1,3}){3})\s+([0-9a-f]{2}(?:[-:][0-9a-f]{2}){5})(?=\s|$)",
        arp_text,
        re.IGNORECASE | re.MULTILINE,
    ):
        if mac.lower().replace("-", ":") == TV_MAC and address not in addresses:
            addresses.append(address)
    return addresses


def _arp_addresses() -> list[str]:
    result = subprocess.run(["arp", "-a"], capture_output=True, text=True, timeout=3)
    return tv_addresses(result.stdout)


def _reachable(address: str, ports: tuple[int, ...]) -> bool:
    for port in ports:
        try:
            with socket.create_connection((address, port), timeout=0.4):
                return True
        except OSError:
            pass
    return False


def _refresh(address: str) -> None:
    # ICMP also refreshes Windows' ARP entry when the device declines to reply.
    try:
        subprocess.run(
            ["ping", "-n", "1", "-w", "350", address],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=2,
        )
    except (OSError, subprocess.TimeoutExpired):
        pass


def find_tv_host(ports: tuple[int, ...] = (2222, 1986)) -> str:
    if os.environ.get("TV_HOST"):
        return os.environ["TV_HOST"]
    if tv_config.get("tv_host"):
        return str(tv_config.get("tv_host"))
    if not TV_MAC:
        raise RuntimeError("Set tv_mac (or tv_host) in tv.config.json, or the TV_HOST environment variable.")
    for candidates in (None, RECENT_ADDRESSES, tuple(f"{SUBNET}.{i}" for i in range(1, 255))):
        if candidates is not None:
            # Only the configured home subnet, never other routes.
            with concurrent.futures.ThreadPoolExecutor(max_workers=32) as pool:
                list(pool.map(_refresh, candidates))
        for address in _arp_addresses():
            if _reachable(address, ports):
                return address
    raise RuntimeError(
        "The TV was not found on the local network. Check that it is powered on "
        "and connected to Wi-Fi. Its previous address may have changed."
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, action="append", help="Service port to check")
    args = parser.parse_args()
    try:
        print(find_tv_host(tuple(args.port or (2222, 1986))))
        return 0
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
        print(str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
