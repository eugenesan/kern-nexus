#!/usr/bin/env bash
# Return a running bare-dev device to fastboot, reliably.
#
# Sequence: clear the wipe marker (devmem, so the next kern boot does
# not wipe+poweroff), native-shell `reboot bootloader` over ACM/UART,
# then — the bare native reboot path does not reliably enter fastboot
# on 6.16/7.3 (observed: Android boot despite BCB + IMEM writes) —
# fall back to adb when Android appears.  Exits 0 only in fastboot.
#
#   bash scripts/dev/reboot-fastboot.sh [/dev/ttyACM0]
set -e
DEV="${1:-/dev/ttyACM0}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

if fastboot devices | grep -q .; then
    echo "already in fastboot"
    exit 0
fi

# Clear the armed wipe marker first (best effort; needs the bare shell).
python3 scripts/dev/uart_exec.py "$DEV" \
    "devmem 0x100f0000 32 0" >/dev/null 2>&1 || true

python3 - "$DEV" <<'PY'
import os, select, sys, termios, time
dev = sys.argv[1]
fd = os.open(dev, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
a = termios.tcgetattr(fd)
a[0] = a[1] = a[3] = 0
a[2] = (a[2] & ~termios.CBAUD) | termios.CS8 | termios.CREAD | termios.CLOCAL
a[4] = a[5] = termios.B115200
a[6][termios.VMIN] = 0
a[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, a)
def drain(secs):
    out = b""
    end = time.time() + secs
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.3)
        if r:
            try:
                out += os.read(fd, 65536)
            except OSError:
                break
    return out
time.sleep(0.5)
os.write(fd, b"\r\n"); drain(2)
os.write(fd, b"exit\r"); drain(3)
os.write(fd, b"reboot bootloader\r"); drain(4)
os.close(fd)
print("native reboot sent")
PY

for _ in $(seq 1 30); do
    if fastboot devices | grep -q .; then
        echo "in fastboot (native reboot)"
        exit 0
    fi
    if adb devices 2>/dev/null | grep -q 'device$'; then
        echo "Android up; adb reboot bootloader..."
        timeout 60 adb reboot bootloader || true
        break
    fi
    sleep 2
done

for _ in $(seq 1 30); do
    if fastboot devices | grep -q .; then
        echo "in fastboot"
        exit 0
    fi
    sleep 2
done
echo "still not in fastboot (try Vol-Down+Power)" >&2
exit 1
