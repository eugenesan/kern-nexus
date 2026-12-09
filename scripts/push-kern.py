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


def _crc16_xmodem(data):
    crc = 0
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021) & 0xFFFF if crc & 0x8000 else (crc << 1) & 0xFFFF
    return crc


def xmodem_send(s, data):
    """Send `data` via XMODEM to busybox `rx` on the device.

    Waits for the receiver's 'C' (CRC mode, 1024-byte STX blocks)
    or NAK (checksum mode, 128-byte SOH blocks), then lockstep
    block/ACK with retries.  Lockstep pacing makes this immune to
    tty buffer overrun at any baudrate.
    """
    buf = bytearray()

    def rb(timeout):
        end = time.time() + timeout
        while time.time() < end:
            if buf:
                return buf.pop(0)
            r, _, _ = select.select([s.fd], [], [], 0.02)
            if s.fd in r:
                try:
                    chunk = os.read(s.fd, 4096)
                except BlockingIOError:
                    continue
                if chunk:
                    buf.extend(chunk)
        return buf.pop(0) if buf else None

    def wb(bts):
        view = memoryview(bts)
        deadline = time.time() + 60
        while view:
            if time.time() > deadline:
                raise SystemExit("timeout writing xmodem block")
            r, w, _ = select.select([s.fd], [s.fd], [], 0.02)
            if s.fd in r:
                try:
                    buf.extend(os.read(s.fd, 4096))
                except BlockingIOError:
                    pass
            if s.fd in w:
                try:
                    view = view[os.write(s.fd, view):]
                except BlockingIOError:
                    pass

    # Negotiate mode: receiver sends 'C' (CRC) or NAK (checksum).
    mode = None
    deadline = time.time() + 60
    while time.time() < deadline and mode is None:
        b = rb(5)
        if b == 0x43:  # 'C'
            mode = "crc"
        elif b == 0x15:  # NAK
            mode = "chk"
        elif b == 0x18:
            raise SystemExit("receiver aborted during negotiation")
    if mode is None:
        raise SystemExit("no XMODEM ready byte from receiver")
    blk = 1024 if mode == "crc" else 128
    print(f"  xmodem mode={mode} block={blk}", flush=True)

    seq = 1
    for off in range(0, len(data), blk):
        chunk = data[off:off + blk]
        chunk = chunk + b"\x1a" * (blk - len(chunk))
        if mode == "crc":
            check = _crc16_xmodem(chunk)
            frame = bytes([0x02, seq, 0xFF ^ seq]) + chunk + check.to_bytes(2, "big")
        else:
            frame = bytes([0x01, seq, 0xFF ^ seq]) + chunk + bytes([sum(chunk) & 0xFF])
        acked = False
        for _ in range(10):
            wb(frame)
            reply_deadline = time.time() + 10
            while time.time() < reply_deadline and not acked:
                b = rb(3)
                if b is None:
                    break
                if b == 0x06:  # ACK
                    acked = True
                elif b == 0x18:
                    raise SystemExit("receiver aborted transfer (CAN)")
                elif b == 0x15:  # NAK -> resend
                    break
                # else: stray byte (log spam on UART); keep waiting
        if not acked:
            raise SystemExit(f"block {seq} not ACKed after 10 tries")
        seq = (seq + 1) & 0xFF
    for _ in range(10):
        wb(b"\x04")  # EOT
        if rb(3) == 0x06:
            return
    raise SystemExit("EOT not ACKed")


def transfer(s, local_path, remote_gz):
    raw = open(local_path, "rb").read()
    md5 = hashlib.md5(raw).hexdigest()
    blob = gzip.compress(raw, 9)
    print(f"{local_path}: {len(raw)}B md5={md5} "
          f"gz={len(blob)}B -> {remote_gz} (xmodem)", flush=True)
    os.write(s.fd, f"busybox rx {remote_gz}\r\n".encode())
    t0 = time.time()
    xmodem_send(s, blob)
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
        # execve replaces the PID1 image; CLOEXEC transports close
        # and the new bare_init reopens them, so our fd goes stale.
        # Close and reopen by path, then wait for the new prompt.
        time.sleep(2)
        os.close(s.fd)
        reopen_deadline = time.time() + 60
        while True:
            try:
                s.fd = os.open(args.dev, os.O_RDWR | os.O_NONBLOCK)
                break
            except OSError:
                if time.time() > reopen_deadline:
                    raise
                time.sleep(2)
        if any(k in args.dev for k in ("ttyUSB", "ttyHSL", "ttyS", "ttyAMA")):
            attrs = termios.tcgetattr(s.fd)
            attrs[4] = attrs[5] = termios.B115200
            termios.tcsetattr(s.fd, termios.TCSANOW, attrs)
        tty.setraw(s.fd)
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
