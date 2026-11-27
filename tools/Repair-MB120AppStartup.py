"""Bound the maintenance-script registration wait without changing Aurora.

Builds a local staged config only. The maintenance shell script cannot register
with AppMgr's native IPC API; timeout=0 leaves its autostart holding the manager
lock indefinitely. A finite timeout lets AppMgr abandon that registration wait.
"""

from __future__ import annotations

import argparse
import hashlib
import re
from pathlib import Path


def repair_config(data: bytes) -> bytes:
    text = data.decode("utf-8")
    section = re.search(
        r"(?m)^\[STARTUP_SERVICES\][\s\S]*?(?=^\[|\Z)", text
    )
    if not section:
        raise ValueError("STARTUP_SERVICES section not found")
    original = section.group()
    if not re.search(r"(?m)^argv1=/data/codex-ssh/start\.sh\s*$", original):
        raise ValueError("Unexpected startup script; refusing to change config")
    replacement, count = re.subn(
        r"(?m)^timeout=0(?=\r?$)", "timeout=10", original
    )
    if count != 1:
        raise ValueError("Expected exactly one unbounded startup timeout")
    return (text[:section.start()] + replacement + text[section.end():]).encode("utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    repaired = repair_config(args.source.read_bytes())
    with args.destination.open("xb") as output:
        output.write(repaired)
    print("Staged config:", args.destination)
    print("SHA-256:", hashlib.sha256(repaired).hexdigest())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
