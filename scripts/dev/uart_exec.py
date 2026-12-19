#!/usr/bin/env python3
"""Run busybox commands over UART/ACM shell. Usage: uart_exec.py DEV CMD...

Resyncs to the native shell, enters busybox `sh`, runs each command and
an `echo __RC__$?` trailer after it; prints `[rc=N]` per command and
exits with the first non-zero rc (all commands still run).  DTR/RTS are
asserted on open so ACM ports don't drop carrier (uart_acm_fixed lesson).
"""
import array
import fcntl
import os
import re
import select
import sys
import termios
import time

DEV = sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyUSB0"
CMDS = sys.argv[2:]
fd = os.open(DEV, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
try:
    fcntl.ioctl(fd, termios.TIOCMSET,
                array.array("I", [termios.TIOCM_DTR | termios.TIOCM_RTS]))
except Exception:
    pass
a = termios.tcgetattr(fd)
a[0] = a[1] = a[3] = 0
a[2] = (a[2] & ~termios.CBAUD) | termios.CS8 | termios.CREAD | termios.CLOCAL
a[4] = a[5] = termios.B115200
a[6][termios.VMIN] = 0
a[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, a)
termios.tcflush(fd, termios.TCIOFLUSH)
SPAM = re.compile(r".*(msm_cpp_notify|msm_isp_process|android_work|"
                  r"random: crng|bq24192).*")
RC_RE = re.compile(r"__RC__(\d+)")


def drain(quiet=2.5, max_total=60.0, label="", want_rc=False):
    out = b""
    start = time.time()
    last_real = time.time()
    while time.time() - start < max_total:
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try:
                chunk = os.read(fd, 65536)
            except OSError:
                break
            if chunk:
                out += chunk
                if want_rc and RC_RE.search(out.decode(errors="replace")):
                    break
                real = [ln for ln in chunk.decode(errors="replace").splitlines()
                        if not SPAM.match(ln)]
                if any(ln.strip() for ln in real):
                    last_real = time.time()
                continue
        if out and time.time() - last_real >= quiet:
            break
    lines = [ln for ln in out.decode(errors="replace").splitlines()
             if not SPAM.match(ln)]
    print(f"===== {label} =====")
    print("\n".join(lines))
    sys.stdout.flush()
    return out.decode(errors="replace")


def send(cmd):
    print(f">>> {cmd}")
    sys.stdout.flush()
    os.write(fd, (cmd + "\r").encode())


drain(quiet=2.5, max_total=12.0, label="settle")
send("exit")
drain(quiet=2.0, max_total=10.0, label="resync")
send("sh")
drain(quiet=2.0, max_total=10.0, label="sh")
first_fail = 0
for cmd in CMDS:
    send(cmd)
    send("echo __RC__$?")
    out = drain(quiet=2.5, max_total=120.0, label=cmd[:60], want_rc=True)
    m = RC_RE.search(out)
    rc = int(m.group(1)) if m else -1
    print(f"[rc={rc}]")
    sys.stdout.flush()
    if rc != 0 and first_fail == 0:
        first_fail = rc if rc > 0 else 1
send("exit")
drain(quiet=2.0, max_total=10.0, label="native")
os.close(fd)
sys.exit(first_fail)
