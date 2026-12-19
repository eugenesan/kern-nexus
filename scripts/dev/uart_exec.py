#!/usr/bin/env python3
"""Run busybox commands over UART shell. Usage: uart_exec.py DEV CMD..."""
import os
import re
import select
import sys
import termios
import time

DEV = sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyUSB0"
CMDS = sys.argv[2:]
fd = os.open(DEV, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
a = termios.tcgetattr(fd)
a[0] = a[1] = a[3] = 0
a[2] = termios.CS8 | termios.CREAD | termios.CLOCAL | termios.B115200
a[6][termios.VMIN] = 0
a[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, a)
termios.tcflush(fd, termios.TCIOFLUSH)
SPAM = re.compile(r".*(msm_cpp_notify|msm_isp_process|android_work|"
                  r"random: crng|bq24192).*")


def drain(quiet=2.5, max_total=60.0, label=""):
    out = b""
    start = time.time()
    last_real = time.time()
    while time.time() - start < max_total:
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            chunk = os.read(fd, 65536)
            if chunk:
                out += chunk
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


def send(cmd):
    print(f">>> {cmd}")
    sys.stdout.flush()
    os.write(fd, (cmd + "\r").encode())


drain(quiet=2.5, max_total=12.0, label="settle")
send("exit")
drain(quiet=2.0, max_total=10.0, label="resync")
send("sh")
drain(quiet=2.0, max_total=10.0, label="sh")
for cmd in CMDS:
    send(cmd)
    drain(quiet=2.5, max_total=45.0, label=cmd[:60])
send("exit")
drain(quiet=2.0, max_total=10.0, label="native")
os.close(fd)
