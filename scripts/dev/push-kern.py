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
  python3 scripts/dev/push-kern.py [--build] [--no-relaunch]
                               [--binary PATH] [--dev /dev/ttyACM0]
  python3 scripts/dev/push-kern.py --busybox-only   # busybox only, no relaunch
  python3 scripts/dev/push-kern.py --busybox        # both, then relaunch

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
        self.dev = dev
        self.fd = os.open(dev, os.O_RDWR | os.O_NONBLOCK)
        if any(k in dev for k in ("ttyUSB", "ttyHSL", "ttyS", "ttyAMA")):
            attrs = termios.tcgetattr(self.fd)
            attrs[4] = attrs[5] = termios.B115200
            termios.tcsetattr(self.fd, termios.TCSANOW, attrs)
        tty.setraw(self.fd)

    def reopen(self, timeout=60):
        """Close and reopen by path (fd goes stale across relaunch
        exec: transports are CLOEXEC and the new image reopens them)."""
        try:
            os.close(self.fd)
        except OSError:
            pass
        deadline = time.time() + timeout
        while True:
            try:
                self.fd = os.open(self.dev, os.O_RDWR | os.O_NONBLOCK)
                break
            except OSError:
                if time.time() > deadline:
                    raise
                time.sleep(2)
        if any(k in self.dev for k in ("ttyUSB", "ttyHSL", "ttyS", "ttyAMA")):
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


def transfer(s, local_path, remote_gz, dev):
    """Push local_path to remote_gz on the device via XMODEM.

    Uses the host `sx` (lrzsz) sender in XMODEM-1K CRC mode against
    busybox `rx` on the device: lockstep block/ACK pacing is
    immune to tty buffer overrun at any baudrate, and no protocol
    code lives in this repo.  Requires lrzsz on the host.
    """
    import tempfile

    raw = open(local_path, "rb").read()
    md5 = hashlib.md5(raw).hexdigest()
    blob = gzip.compress(raw, 9)
    print(f"{local_path}: {len(raw)}B md5={md5} "
          f"gz={len(blob)}B -> {remote_gz} (xmodem/sx)", flush=True)
    fd_tmp, tmpgz = tempfile.mkstemp(suffix=".gz")
    try:
        os.write(fd_tmp, blob)
        os.close(fd_tmp)
        os.write(s.fd, f"busybox rx {remote_gz}\r\n".encode())
        time.sleep(0.5)  # let rx set raw mode and send its 'C'
        os.close(s.fd)
        ttyfd = os.open(dev, os.O_RDWR)
        t0 = time.time()
        try:
            tty.setraw(ttyfd)
            r = subprocess.run(["sx", "-k", tmpgz], stdin=ttyfd,
                               stdout=ttyfd, stderr=subprocess.PIPE,
                               timeout=900)
        finally:
            os.close(ttyfd)
        if r.returncode != 0:
            raise SystemExit(
                f"sx failed rc={r.returncode}: "
                f"{r.stderr.decode('utf-8', 'replace')[-400:]!r}")
        print(f"  transferred in {time.time()-t0:.1f}s", flush=True)
    finally:
        try:
            os.unlink(tmpgz)
        except OSError:
            pass
    s.reopen()
    try:
        s.expect(rb"/ # ", 60)
    except TimeoutError:
        # Reopening the tty dropped DTR and the busybox shell took
        # the hangup (EOF exit); we are back at the native prompt.
        # Re-enter busybox for the install steps.
        s.enter_busybox()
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


def transfer_ymodem(s, local_path, remote_bin):
    """Push local_path to remote_bin via the native-shell YMODEM-1K
    `rx` builtin (scripts/dev/ymodem-transfer.py protocol core).
    Returns the md5 of the local file.  Caller must be at the native
    prompt; leaves the device back at the native prompt after the
    summary line, then the caller verifies via busybox md5sum."""
    import importlib.util
    here = os.path.dirname(os.path.abspath(__file__))
    spec = importlib.util.spec_from_file_location(
        "ymodem_transfer", os.path.join(here, "ymodem-transfer.py"))
    yt = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(yt)

    raw = open(local_path, "rb").read()
    md5 = hashlib.md5(raw).hexdigest()
    print(f"{local_path}: {len(raw)}B md5={md5} -> {remote_bin} (ymodem)", flush=True)
    os.write(s.fd, f"rx {remote_bin}\r\n".encode())
    # NOTE: do not pump/flush here or the receiver's 'C' requests are lost;
    # yt.send_file waits for the first 'C' itself.
    t0 = time.time()
    yt.send_file(s.fd, local_path, remote_bin)
    print(f"  transferred in {time.time()-t0:.1f}s", flush=True)
    # Device prints a summary line then the next bare-sh> prompt.
    s.expect(rb"bare-sh> ", 30)
    return md5


def verify_md5(s, remote, expect_md5):
    """md5sum <remote> in busybox and compare.  Drains stale prompt
    bytes first and waits for the hex digest itself (Serial.cmd can
    return instantly on a buffered prompt after enter_busybox)."""
    for _attempt in range(3):
        s.pump(1)
        os.write(s.fd, f"md5sum {remote}\r\n".encode())
        try:
            out = s.expect(rb"[0-9a-f]{32}", 120)
        except TimeoutError:
            continue
        m = re.search(r"([0-9a-f]{32})", out)
        if m and m.group(1) == expect_md5:
            return True
        print(f"  md5 verify retry: got {m.group(1) if m else '?'}", flush=True)
        try:
            s.exit_to_native()
            s.enter_busybox()
        except TimeoutError:
            pass
    return False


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
    ap.add_argument("--ymodem", action="store_true",
                    help="transfer via native-shell YMODEM-1K rx builtin "
                         "instead of gzip+XMODEM/sx (no lrzsz needed)")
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
        if args.ymodem:
            s.exit_to_native()
            if not args.busybox_only:
                md5 = transfer_ymodem(s, kern_bin, "/data/kern-nexus.new")
                s.enter_busybox()
                s.cmd("chmod +x /data/kern-nexus.new", timeout=30)
                if not verify_md5(s, "/data/kern-nexus.new", md5):
                    raise SystemExit(f"md5 mismatch for /data/kern-nexus.new: expected {md5}")
                print(f"  /data/kern-nexus.new verified md5={md5}", flush=True)
            if args.busybox or args.busybox_only:
                s.exit_to_native()
                bmd5 = transfer_ymodem(s, busybox_bin, "/data/busybox.new")
                s.enter_busybox()
                s.cmd("chmod +x /data/busybox.new", timeout=30)
                if not verify_md5(s, "/data/busybox.new", bmd5):
                    raise SystemExit(f"md5 mismatch for /data/busybox.new: expected {bmd5}")
        else:
            s.enter_busybox()
            if not args.busybox_only:
                md5 = transfer(s, kern_bin, "/data/kern-nexus.new.gz", args.dev)
                install(s, "/data/kern-nexus.new.gz", "/data/kern-nexus.new", md5)
            if args.busybox or args.busybox_only:
                bmd5 = transfer(s, busybox_bin, "/data/busybox.new.gz", args.dev)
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
        # and the new bare_init reopens them -- our fd goes stale.
        time.sleep(2)
        s.reopen()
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
