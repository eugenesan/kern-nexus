#!/usr/bin/env python3
"""Grab the Nexus 5 framebuffer over the bare-dev ACM shell.

The device is left untouched: this drives the busybox shell on
/dev/ttyACM0 to `dd` each /dev/fb0 page through gzip+base64, then
decodes and converts host-side to PNG (half resolution unless --full).
The visible page is one of the saved PNGs (the others are stale
buffers the display manager flips between).

Usage: python3 scripts/screen-grab.py [--outdir DIR] [--full]
       [--dev /dev/ttyACM0] [--timeout SECONDS]
"""

import argparse
import base64
import gzip
import hashlib
import re
import select
import sys
import time
import tty

try:
    import numpy as np
    from PIL import Image
except ImportError as err:  # pragma: no cover
    raise SystemExit(f"screen-grab needs numpy+Pillow: {err}")


class AcmShell:
    def __init__(self, dev):
        import os

        self.fd = os.open(dev, os.O_RDWR | os.O_NONBLOCK)
        tty.setraw(self.fd)
        self._pump(2)
        os.write(self.fd, b"sh\r\n")
        self._pump(3)
        os.write(self.fd, b"stty -echo 2>/dev/null\r\n")
        self._pump(2)

    def _pump(self, seconds):
        import os

        end = time.time() + seconds
        out = b""
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.2)
            if self.fd in r:
                try:
                    d = os.read(self.fd, 262144)
                except BlockingIOError:
                    d = b""
                if d:
                    out += d
        return out.decode("utf-8", "replace")

    def run_until_prompt(self, cmd, timeout):
        import os

        os.write(self.fd, cmd.encode() + b"\r\n")
        end = time.time() + timeout
        out = b""
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.5)
            if self.fd in r:
                try:
                    d = os.read(self.fd, 1048576)
                except BlockingIOError:
                    d = b""
                if d:
                    out += d
                    if out.rstrip().endswith(b"/ #"):
                        break
        return out.decode("utf-8", "replace")

    def close(self):
        import os

        os.close(self.fd)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dev", default="/dev/ttyACM0")
    ap.add_argument("--outdir", default="/tmp/opencode")
    ap.add_argument("--full", action="store_true",
                    help="keep native resolution instead of halving")
    ap.add_argument("--timeout", type=int, default=600,
                    help="per-page transfer timeout seconds")
    args = ap.parse_args()

    try:
        sh = AcmShell(args.dev)
    except OSError as err:
        raise SystemExit(
            f"cannot open {args.dev}: {err}\n"
            "Is the device booted into kern (dev image, ACM gadget up)?")

    # Geometry from sysfs, with Nexus 5 fallbacks.
    width, total_h, stride, bpp = 1080, 5760, 4352, 32
    geo = sh.run_until_prompt(
        "cat /sys/class/graphics/fb0/virtual_size "
        "/sys/class/graphics/fb0/stride "
        "/sys/class/graphics/fb0/bits_per_pixel", 30)
    m = re.search(r"(\d+),(\d+)", geo)
    if m:
        width, total_h = int(m.group(1)), int(m.group(2))
    nums = [int(x) for x in re.findall(r"\b\d{3,5}\b", geo)]
    if len(nums) >= 3:
        stride, bpp = nums[-2], nums[-1]
    page_h = 1920 if width == 1080 else total_h // 3
    print(f"fb0: {width}x{total_h} stride={stride} bpp={bpp} "
          f"page_h={page_h}")

    import os
    os.makedirs(args.outdir, exist_ok=True)
    expected = stride * page_h
    for page in range(3):
        marker = f"BEGINP{page}"
        cmd = (f"echo {marker}; dd if=/dev/fb0 bs={stride} "
               f"skip={page * page_h} count={page_h} 2>/dev/null | "
               f"gzip -9 | base64; echo ENDP{page}")
        t0 = time.time()
        txt = sh.run_until_prompt(cmd, args.timeout)
        m = re.search(rf"{marker}\r\n(.*?)\r\nENDP{page}\r\n", txt, re.S)
        if not m:
            print(f"page {page}: no marker (transfer failed/short)")
            continue
        b64 = "".join(re.findall(r"[A-Za-z0-9+/=]+", m.group(1)))
        try:
            raw = gzip.decompress(base64.b64decode(b64, validate=True))
        except Exception as err:
            print(f"page {page}: decode failed: {err}")
            continue
        if len(raw) < expected:
            print(f"page {page}: short read {len(raw)}/{expected} (EOF)")
            continue
        arr = np.frombuffer(raw[:expected], dtype=np.uint8)
        arr = arr.reshape(page_h, stride)[:, : width * 4]
        arr = arr.reshape(page_h, width, 4)[:, :, [2, 1, 0]]  # XRGB -> RGB
        img = Image.fromarray(np.ascontiguousarray(arr), "RGB")
        if not args.full:
            img = img.resize((width // 2, page_h // 2), Image.LANCZOS)
        out = os.path.join(args.outdir, f"screen-page{page}.png")
        img.save(out)
        print(f"page {page}: {len(raw)} bytes in {time.time()-t0:.1f}s "
              f"md5={hashlib.md5(raw).hexdigest()} -> {out}")
    sh.close()


if __name__ == "__main__":
    main()
