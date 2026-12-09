#!/usr/bin/env python3
"""Hot-push a new kern (and optionally busybox) binary to a running
bare-dev device over UART and relaunch it in place -- no image
rebuild cycle, no fastboot round-trip.

Flow: gzip+base64 the binary to /data/kern-nexus.new on the device
(md5-verified), leave busybox sh back to the native shell, then run
the native `relaunch` builtin, which execve()s the pushed binary
as PID 1.  On any failure before the exec the old kern keeps
running untouched.

Usage:
  python3 scripts/push-kern.py [--build] [--no-relaunch]
                               [--binary PATH] [--dev /dev/ttyACM0]
  python3 scripts/push-kern.py --busybox-only   # busybox only, no relaunch
  python3 scripts/push-kern.py --busybox        # both, then relaunch

Kern and busybox transfers are separate operations (each is minutes
at 115200 baud); combine only when you mean to.  If a transfer is
interrupted the device shell may wedge on the orphaned base64 -d;
recover with the native shell reboot on the other transport, or a
power cycle.
"""

import argparse
import base64
import gzip
import hashlib
import os
import re
import select
import subprocess
import sys
import termios
import time
import tty


class Serial:
    def __init__(self, dev):
        self.fd = os.open(dev, os.O_RDWR | os.O_NONBLOCK)
        if any(k in dev for k in ("ttyUSB", "ttyHSL", "ttyS", "ttyAMA")):
            attrs = termios.tcgetattr(self.fd)
            attrs[4] = attrs[5] = termios.B115200
            termios.tcsetattr(self.fd, termios.TCSANOW, attrs)
        tty.setraw(self.fd)

    def pump(self, seconds):
        end = time.time() + seconds
        out = b""
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.1)
            if self.fd in r:
                try:
                    d = os.read(self.fd, 262144)
                except BlockingIOError:
                    d = b""
                if d:
                    out += d
        return out

    def expect(self, pattern, timeout):
        """Read until regex (bytes) matches; return decoded text so far."""
        end = time.time() + timeout
        out = b""
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.5)
            if self.fd in r:
                try:
                    d = os.read(self.fd, 262144)
                except BlockingIOError:
                    d = b""
                if d:
                    out += d
                    if re.search(pattern, out):
                        return out.decode("utf-8", "replace")
        raise TimeoutError(f"timed out waiting for {pattern!r}; "
                           f"tail={out[-300:]!r}")

    def cmd(self, line, timeout=30):
        os.write(self.fd, line.encode() + b"\r\n")
        return self.expect(rb"/ # |bare-sh> ", timeout)

    def write_stream(self, data):
        # Pace writes: the device tty input buffer is only a few KB
        # and canonical-mode overrun silently discards bytes.  ~100
        # KB/s keeps well ahead of UART-rate consumption needs
        # while staying drainable by base64 -d on the device.
        view = memoryview(data)
        sent = 0
        while sent < len(data):
            r, w, _ = select.select([self.fd], [self.fd], [], 0.2)
            if self.fd in r:
                try:
                    os.read(self.fd, 262144)  # discard echo/log spam
                except BlockingIOError:
                    pass
            if self.fd in w:
                try:
                    sent += os.write(self.fd, view[sent:sent + 1024])
                    time.sleep(0.01)
                except BlockingIOError:
                    pass
        return sent

    def enter_busybox(self):
        os.write(self.fd, b"\r\n")
        self.pump(1)
        os.write(self.fd, b"sh\r\n")
        out = self.expect(rb"/ # ", 15)
        if "[busybox sh exited]" in out:
            os.write(self.fd, b"\r\n")
            self.pump(1)
            os.write(self.fd, b"sh\r\n")
            out = self.expect(rb"/ # ", 15)
        os.write(self.fd, b"stty -echo 2>/dev/null\r\n")
        self.expect(rb"/ # ", 15)
        return out

    def exit_to_native(self):
        for _ in range(3):
            os.write(self.fd, b"exit\r\n")
            try:
                out = self.expect(rb"bare-sh> ", 8)
                return out
            except TimeoutError:
                continue
        raise TimeoutError("could not return to native shell")


def transfer(s, local_path, remote_gz):
    raw = open(local_path, "rb").read()
    md5 = hashlib.md5(raw).hexdigest()
    blob = base64.encodebytes(gzip.compress(raw, 9))
    print(f"{local_path}: {len(raw)}B md5={md5} "
          f"gz+b64={len(blob)}B -> {remote_gz}", flush=True)
    s.cmd(f"base64 -d > {remote_gz}", timeout=15)
    time.sleep(0.3)
    t0 = time.time()
    s.write_stream(blob)
    os.write(s.fd, b"\x04")  # canonical EOF at fresh line
    s.expect(rb"/ # ", 120)
    print(f"  transferred in {time.time()-t0:.1f}s", flush=True)
    return md5


def install(s, remote_gz, remote_bin, expect_md5):
    out = s.cmd(f"gzip -dc {remote_gz} > {remote_bin} && chmod +x {remote_bin} "
                f"&& md5sum {remote_bin}", timeout=300)
    m = re.search(r"([0-9a-f]{32})\s+" + re.escape(remote_bin), out)
    if not m:
        m = re.search(r"\b([0-9a-f]{32})\b", out)
    if not m or m.group(1) != expect_md5:
        raise SystemExit(f"md5 mismatch for {remote_bin}: "
                         f"{m.group(1) if m else '?'} != {expect_md5}\n"
                         f"device output tail: {out[-400:]!r}")
    print(f"  {remote_bin} verified md5={expect_md5}", flush=True)


def main():
    sys.stdout.reconfigure(line_buffering=True)
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--binary",
                    help="kern binary (default: $KERN_NEXUS_BUILD/kern-nexus-bare)")
    ap.add_argument("--busybox", action="store_true",
                    help="also push busybox-armhf to /bin/busybox before relaunch")
    ap.add_argument("--busybox-only", action="store_true",
                    help="push busybox only (no kern transfer, no relaunch)")
    ap.add_argument("--build", action="store_true",
                    help="run build-image-bare.sh --dev --no-publish first")
    ap.add_argument("--no-relaunch", action="store_true",
                    help="transfer+verify only, leave old kern running")
    ap.add_argument("--dev", default="/dev/ttyACM0",
                    help="serial device (ACM default; UART works too)")
    args = ap.parse_args()

    build_root = os.environ.get(
        "KERN_NEXUS_BUILD", "/tmp/kern-nexus/artifacts/build")
    kern_bin = args.binary or os.path.join(build_root, "kern-nexus-bare")
    busybox_bin = os.path.join(build_root, "busybox-armhf")

    if args.build:
        print("building (build-image-bare.sh --dev --no-publish)...",
              flush=True)
        root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        subprocess.run(["bash", "scripts/build-image-bare.sh", "--dev",
                        "--no-publish"], cwd=root, check=True)

    for path, tag in ([] if args.busybox_only else [(kern_bin, "kern")]) + \
            ([(busybox_bin, "busybox")]
             if (args.busybox or args.busybox_only) else []):
        if not os.path.isfile(path):
            raise SystemExit(f"{tag} binary not found: {path} "
                             "(build first or pass --binary)")

    s = Serial(args.dev)
    try:
        # Best-effort cleanup of any foreground pipeline orphaned by
        # a previously interrupted transfer on this shell.
        os.write(s.fd, b"\x03\x03")
        s.pump(1)
        os.write(s.fd, b"\x04\x04")
        s.pump(1)
        s.enter_busybox()
        if not args.busybox_only:
            md5 = transfer(s, kern_bin, "/data/kern-nexus.new.gz")
            install(s, "/data/kern-nexus.new.gz", "/data/kern-nexus.new", md5)
        if args.busybox or args.busybox_only:
            bmd5 = transfer(s, busybox_bin, "/data/busybox.new.gz")
            install(s, "/data/busybox.new.gz", "/data/busybox.new", bmd5)
            out = s.cmd("cp /data/busybox.new /bin/busybox && "
                        "md5sum /bin/busybox", timeout=60)
            if bmd5 not in out:
                print("warning: /bin/busybox replace not verified "
                      "(ramdisk may be read-only); new busybox is at "
                      "/data/busybox.new", flush=True)
            else:
                print("  /bin/busybox replaced", flush=True)
        if args.no_relaunch or args.busybox_only:
            print("transferred; old kern still running (no relaunch)")
            return
        s.exit_to_native()
        os.write(s.fd, b"relaunch\r\n")
        out = s.expect(rb"bare-sh> ", 180)
        print("relaunched; native shell back:", flush=True)
        os.write(s.fd, b"version\r\n")
        out = s.expect(rb"kern version|bare-init", 60)
        print(out[-300:], flush=True)
        print("push-kern: new binary running in place")
    finally:
        os.close(s.fd)


if __name__ == "__main__":
    main()
