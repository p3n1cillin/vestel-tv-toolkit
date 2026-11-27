"""Create the TV's ADB key for controlling the Fire TV Stick.

Writes a small text key file the TV-side client (firetv/mb120_adb.c) reads
without an ASN.1 parser:

    line 1: modulus n, hex (big-endian)
    line 2: private exponent d, hex (big-endian)
    line 3: Android ADB public key (base64 RSAPublicKey + " mb120@tv")

The key never leaves this PC and the TV. Default output is .secrets/ (ignored).
"""

from __future__ import annotations

import argparse
import base64
import struct
import sys
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric import rsa

WORDS = 64  # 2048-bit


def android_public_key(n: int, e: int) -> str:
    n0inv = (-pow(n, -1, 1 << 32)) % (1 << 32)
    rr = pow(2, 2 * 32 * WORDS, n)
    words = lambda v: struct.pack("<" + "I" * WORDS, *[(v >> (32 * i)) & 0xFFFFFFFF for i in range(WORDS)])
    blob = struct.pack("<II", WORDS, n0inv) + words(n) + words(rr) + struct.pack("<i", e)
    return base64.b64encode(blob).decode("ascii") + " mb120@tv"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    root = Path(__file__).resolve().parent.parent
    parser.add_argument("--out", type=Path, default=root / ".secrets" / "firetv.adbkey")
    parser.add_argument("--force", action="store_true", help="replace an existing key")
    args = parser.parse_args()
    if args.out.exists() and not args.force:
        print(f"{args.out} already exists; keeping it (use --force to replace).")
        return 0
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    numbers = key.private_numbers()
    n, d = numbers.public_numbers.n, numbers.d
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(f"{n:0512x}\n{d:0512x}\n{android_public_key(n, 65537)}\n", encoding="ascii")
    print(f"Wrote {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
