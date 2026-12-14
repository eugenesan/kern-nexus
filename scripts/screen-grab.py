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
import os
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
        import termios

        self.fd = os.open(dev, os.O_RDWR | os.O_NONBLOCK)
        if any(k in dev for k in ("ttyUSB", "ttyHSL", "ttyS", "ttyAMA")):
            # Hardware UART: set baud before raw mode (setraw keeps speeds).
            attrs = termios.tcgetattr(self.fd)
            attrs[4] = attrs[5] = termios.B115200
            termios.tcsetattr(self.fd, termios.TCSANOW, attrs)
        tty.setraw(self.fd)
        self._pump(2)
        os.write(self.fd, b"sh\r\n")
        out = self._pump(3)
        if "[busybox sh exited]" in out:
            # Shell died on spawn (tty hangup state from a previous
            # interrupted session); wake the native shell and retry.
            os.write(self.fd, b"\r\n")
            self._pump(1)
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

    def run_until_prompt(self, cmd, timeout, expect=None, end_re=None):
        import os

        # Drain any spare prompt first (the shell emits two).
        self._pump(0.5)
        os.write(self.fd, cmd.encode() + b"\r\n")
        end = time.time() + timeout
        out = b""
        last_report = time.time()
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.5)
            if self.fd in r:
                try:
                    d = os.read(self.fd, 1048576)
                except BlockingIOError:
                    d = b""
                if d:
                    out += d
                    if end_re is not None:
                        # Line-anchored end marker + following prompt:
                        # the echoed command contains the marker text
                        # mid-line, so neither substring nor bare
                        # prompt checks are reliable alone.
                        if re.search(end_re, out):
                            break
                    elif out.rstrip().endswith(b"/ #") and (
                            expect is None or expect in out):
                        break
                    if time.time() - last_report >= 10:
                        print(f"  ... {len(out)} bytes received",
                              file=sys.stderr, flush=True)
                        last_report = time.time()
        return out.decode("utf-8", "replace")

    def close(self):
        import os

        os.close(self.fd)


def main():
    sys.stdout.reconfigure(line_buffering=True)
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dev", default="/dev/ttyUSB0",
                    help="serial device (UART preferred: the ACM tty "
                         "wedges busybox sh after interrupted grabs)")
    ap.add_argument("--outdir",
                    default=os.path.join(
                        os.environ.get(
                            "KERN_NEXUS_TESTS",
                            os.path.join(
                                os.environ.get("KERN_NEXUS_TMP", "/tmp/kern-nexus"),
                                "artifacts",
                                "tests")),
                        "shots"))
    ap.add_argument("--full", action="store_true",
                    help="keep native resolution instead of halving")
    ap.add_argument("--raw", action="store_true",
                    help="save raw framebuffer pages instead of PNG")
    ap.add_argument("--timeout", type=int, default=120,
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
        "/sys/class/graphics/fb0/bits_per_pixel", 30, expect=b"1080,")
    m = re.search(r"(?m)^(\d+),(\d+)\r?$", geo)
    if m:
        width, total_h = int(m.group(1)), int(m.group(2))
    pure = [ln.strip() for ln in geo.splitlines()
            if re.fullmatch(r"\d+", ln.strip())]
    if len(pure) >= 2:
        stride, bpp = int(pure[0]), int(pure[1])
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
               f"busybox gzip -9 | busybox base64; echo ENDP{page}")
        t0 = time.time()
        txt = sh.run_until_prompt(cmd, args.timeout,
                                  end_re=rb"(?m)^ENDP\d+\r\n/ #")
        m = re.search(rf"{marker}\r\n(.*?)\r\nENDP{page}\r\n", txt, re.S)
        if not m:
            print(f"page {page}: no marker (transfer failed/short)")
            continue
        # Kernel log lines interleave into the byte stream (even
        # mid-base64-line) on the UART: strip "[time] ..." log
        # lines first, which rejoins split base64 lines, then take
        # the remaining base64 alphabet stream.
        seg = re.sub(r"\[\s*\d+\.\d+\][^\r\n]*\r\n", "", m.group(1))
        b64 = "".join(re.findall(r"[A-Za-z0-9+/=]+", seg))
        try:
            raw = gzip.decompress(base64.b64decode(b64, validate=True))
        except Exception as err:
            print(f"page {page}: decode failed: {err}")
            continue
        if len(raw) < expected:
            print(f"page {page}: short read {len(raw)}/{expected} (EOF)")
            continue
        if args.raw:
            out = os.path.join(args.outdir, f"screen-page{page}.raw")
            open(out, "wb").write(raw[:expected])
            print(f"page {page}: {len(raw)} bytes in {time.time()-t0:.1f}s "
                  f"md5={hashlib.md5(raw).hexdigest()} -> {out}")
            continue
        arr = np.frombuffer(raw[:expected], dtype=np.uint8)
        arr = arr.reshape(page_h, stride)[:, : width * 4]
        # fb memory is RGBA byte order (our flush swaps LVGL's
        # XRGB words to match the MDP pipe; see bsp_nexus5.c).
        arr = arr.reshape(page_h, width, 4)[:, :, [0, 1, 2]]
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
