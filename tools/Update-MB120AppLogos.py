"""Copy each Fire TV app's own TV banner into dist/logos for the home screen.

Android TV apps ship an official 16:9 launcher banner. This pulls every
installed launcher app's APK from the Fire TV Stick over network ADB (using the
TV's already-approved key, so no new prompt appears on the stick), reads the
banner from the APK and writes dist/logos/<package>.jpg.

    pip install androguard pillow cryptography
    python tools/Update-MB120AppLogos.py [--host FIRE_TV_IP]   (or firetv_host in tv.config.json)

Needs adb (Android platform-tools) on PATH. dist/logos is kept out of Git: the
banners belong to their apps and are regenerated from the user's own stick.
"""

from __future__ import annotations

import argparse
import io
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NS = "{http://schemas.android.com/apk/res/android}"
DENSITY = ["xxxhdpi", "xxhdpi", "xhdpi", "hdpi", "", "mdpi", "ldpi"]
SIZE = (640, 360)
SKIP = {"com.amazon.spiderpork", "com.amazon.shoptv.firetv.client", "com.amazon.firetv.troubleshooting"}


def write_vendor_key(src: Path, dest: Path) -> None:
    """adb wants a PEM key; the TV stores the same key as hex modulus/exponent."""
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import rsa

    lines = src.read_text().split("\n")
    n, d, e = int(lines[0].strip(), 16), int(lines[1].strip(), 16), 65537
    p, q = rsa.rsa_recover_prime_factors(n, e, d)
    key = rsa.RSAPrivateNumbers(p, q, d, rsa.rsa_crt_dmp1(d, p), rsa.rsa_crt_dmq1(d, q), rsa.rsa_crt_iqmp(p, q),
                                rsa.RSAPublicNumbers(e, n)).private_key()
    dest.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.TraditionalOpenSSL,
                                       serialization.NoEncryption()))
    Path(str(dest) + ".pub").write_text(lines[2].strip() + "\n")


def adb(serial: str, *args: str, env: dict, timeout: int = 60) -> str:
    out = subprocess.run(["adb", "-s", serial, *args], capture_output=True, text=True, env=env, timeout=timeout)
    return out.stdout.replace("\r", "")


def best_raster(apk, rid: int) -> str | None:
    best = None
    for cfg, entry in apk.get_android_resources().get_resolved_res_configs(rid):
        if entry.endswith(".xml"):
            continue
        parts = [p for p in (cfg.get_qualifier() or "").split("-") if p]
        if any(len(p) == 2 and p.isalpha() for p in parts):
            continue  # translated variant
        dens = next((p for p in parts if p.endswith("dpi")), "")
        rank = DENSITY.index(dens) if dens in DENSITY else 9
        if best is None or rank < best[0]:
            best = (rank, entry)
    return best[1] if best else None


def corner_colour(im):
    px = [im.getpixel(xy) for xy in ((2, 2), (im.width - 3, 2), (2, im.height - 3), (im.width - 3, im.height - 3))]
    return tuple(sorted(c[i] for c in px)[1] for i in range(3))


def tile(im, is_banner: bool):
    """Return a SIZE RGB banner; small logos on big splash screens are re-framed."""
    from PIL import Image, ImageChops

    im = im.convert("RGBA")
    if not is_banner:
        # Square icon only: centre it on a darkened version of its own colour.
        opaque = [p for p in list(im.resize((32, 32)).getdata()) if p[3] > 200] or [(40, 48, 60, 255)]
        avg = tuple(int(sum(p[i] for p in opaque) / len(opaque) * 0.35) for i in range(3))
        out = Image.new("RGBA", SIZE, avg + (255,))
        icon = im.copy()
        icon.thumbnail((int(SIZE[1] * 0.62),) * 2, Image.LANCZOS)
        out.alpha_composite(icon, ((SIZE[0] - icon.width) // 2, (SIZE[1] - icon.height) // 2))
        return out.convert("RGB")
    flat = Image.new("RGBA", im.size, (0, 0, 0, 255))
    flat.alpha_composite(im)
    flat = flat.convert("RGB")
    bg = corner_colour(flat)
    diff = ImageChops.difference(flat, Image.new("RGB", flat.size, bg)).convert("L").point(lambda v: 255 if v > 24 else 0)
    box = diff.getbbox()
    if box and (box[2] - box[0]) * (box[3] - box[1]) < 0.12 * flat.width * flat.height:
        # A splash screen with a small logo: crop to the logo and enlarge it.
        logo = flat.crop(box)
        scale = min(SIZE[0] * 0.56 / logo.width, SIZE[1] * 0.42 / logo.height)
        logo = logo.resize((max(1, int(logo.width * scale)), max(1, int(logo.height * scale))), Image.LANCZOS)
        out = Image.new("RGB", SIZE, bg)
        out.paste(logo, ((SIZE[0] - logo.width) // 2, (SIZE[1] - logo.height) // 2))
        return out
    return flat.resize(SIZE, Image.LANCZOS)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import tv_config
    parser.add_argument("--host", default=tv_config.get("firetv_host"), required=not tv_config.get("firetv_host"),
                        help="Fire TV Stick address")
    parser.add_argument("--key", default=str(ROOT / ".secrets" / "firetv.adbkey"))
    parser.add_argument("--out", default=str(ROOT / "dist" / "logos"))
    args = parser.parse_args()

    from androguard.core.apk import APK
    from PIL import Image
    try:
        from loguru import logger
        logger.remove()
    except ImportError:
        pass

    serial = f"{args.host}:5555"
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="mb120-logos-"))
    env = dict(os.environ, ADB_VENDOR_KEYS=str(work / "adbkey"))
    try:
        write_vendor_key(Path(args.key), work / "adbkey")
        subprocess.run(["adb", "kill-server"], capture_output=True, env=env)
        subprocess.run(["adb", "connect", serial], capture_output=True, env=env, timeout=30)
        listing = adb(serial, "shell", "cmd package query-activities --brief -a android.intent.action.MAIN "
                      "-c android.intent.category.LEANBACK_LAUNCHER", env=env)
        pkgs = sorted({line.strip().split("/")[0] for line in listing.split("\n") if "/" in line} - SKIP)
        written = []
        for pkg in pkgs:
            path = next((line.split(":", 1)[1] for line in adb(serial, "shell", "pm", "path", pkg, env=env).split("\n")
                         if line.endswith("base.apk")), None)
            if not path:
                continue
            local = work / f"{pkg}.apk"
            adb(serial, "pull", path, str(local), env=env, timeout=600)
            if not local.exists():
                print(f"{pkg}: could not copy the app", file=sys.stderr)
                continue
            apk = APK(str(local))
            app = apk.get_android_manifest_xml().find("application")
            ref = app.get(NS + "banner") or app.get(NS + "icon")
            entry = ref and ref.startswith("@") and best_raster(apk, int(ref[1:], 16))
            if entry:
                img = Image.open(io.BytesIO(apk.get_file(entry)))
                tile(img, bool(app.get(NS + "banner"))).save(out / f"{pkg}.jpg", quality=88, optimize=True)
                written.append(pkg)
                print(f"{pkg}: {entry}")
            else:
                print(f"{pkg}: no bitmap banner or icon", file=sys.stderr)
            local.unlink()
        print(f"{len(written)} logos in {out}")
    finally:
        subprocess.run(["adb", "disconnect", serial], capture_output=True, env=env)
        subprocess.run(["adb", "kill-server"], capture_output=True, env=env)
        shutil.rmtree(work, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
