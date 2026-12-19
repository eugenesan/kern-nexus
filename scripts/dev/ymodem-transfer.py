#!/usr/bin/env python3
"""YMODEM-1K file transfer to/from a running bare-dev device.

Usage:
  ymodem-transfer.py send --dev /dev/ttyACM0 LOCAL REMOTE_PATH
  ymodem-transfer.py recv --dev /dev/ttyACM0 REMOTE_PATH LOCAL

Device side is the native-shell `rx`/`sx` builtins (dev builds only).
1 KiB blocks, CRC-16/CCITT, ACK/NAK with retransmission.  Over ACM this
runs at USB bulk speed, far faster than the gzip+base64 fallback at
115200 baud.  All protocol bytes stay off stdout; progress goes to
stderr and a one-line summary (size + md5) is printed at the end.
"""
import argparse
import hashlib
import os
import select
import sys
import termios
import time

SOH, STX, EOT, ACK, NAK, CAN, CRC_REQ = 0x01, 0x02, 0x04, 0x06, 0x15, 0x18, ord('C')
TIMEOUT = 15.0


def crc16(data: bytes) -> int:
    crc = 0
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = (crc << 1) ^ 0x1021 if crc & 0x8000 else crc << 1
    return crc & 0xFFFF


def open_dev(path):
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
    try:
        import array, fcntl
        fcntl.ioctl(fd, termios.TIOCMSET,
                    array.array("I", [termios.TIOCM_DTR | termios.TIOCM_RTS]))
    except Exception:
        pass
    attrs = termios.tcgetattr(fd)
    attrs[0] = 0
    attrs[1] = 0
    attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL | termios.B115200
    attrs[3] = 0
    attrs[6][termios.VMIN] = 1
    attrs[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    termios.tcflush(fd, termios.TCIOFLUSH)
    return fd


DEBUG = bool(os.environ.get('YM_DEBUG'))

def read_exact(fd, n, timeout=TIMEOUT):
    buf = bytearray()
    deadline = time.time() + timeout
    while len(buf) < n:
        left = deadline - time.time()
        if left <= 0:
            raise TimeoutError(f"timeout reading {n} bytes (got {len(buf)})")
        r, _, _ = select.select([fd], [], [], left)
        if not r:
            raise TimeoutError(f"timeout reading {n} bytes (got {len(buf)})")
        chunk = os.read(fd, n - len(buf))
        if not chunk:
            raise EOFError("serial EOF")
        buf += chunk
        if DEBUG:
            print(f'[ym rx {len(buf)}/{n}]', chunk[:32].hex(), file=sys.stderr)
    return bytes(buf)


def read_byte(fd, timeout=TIMEOUT):
    return read_exact(fd, 1, timeout)[0]


def write_all(fd, data):
    while data:
        try:
            _, w, _ = select.select([], [fd], [], 10.0)
            if not w:
                raise TimeoutError("write stall")
            n = os.write(fd, data)
        except BlockingIOError:
            continue
        data = data[n:]


def wait_for(fd, wanted, timeout=60.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        c = read_byte(fd, max(1.0, deadline - time.time()))
        if c in wanted:
            return c
    raise TimeoutError(f"waiting for {wanted}")


def send_file(fd, local, remote):
    data = open(local, "rb").read()
    name = os.path.basename(local)
    size = len(data)
    wait_for(fd, {CRC_REQ, NAK})
    # Header block 0
    hdr_name = name.encode() + b"\0" + str(size).encode() + b"\0"
    hdr = bytearray(128)
    hdr[:len(hdr_name)] = hdr_name
    block = bytes([SOH, 0, 0xFF]) + bytes(hdr)
    c = crc16(bytes(hdr))
    block += bytes([c >> 8, c & 0xFF])
    for _ in range(10):
        write_all(fd, block)
        ack = read_byte(fd)
        if ack == ACK:
            break
        if ack != NAK:
            raise RuntimeError(f"header: unexpected byte {ack:#x}")
    else:
        raise RuntimeError("header not ACKed")
    # Receiver sends 'C' after the header ACK; consume it (tolerate
    # receivers that go straight to data without it).
    try:
        read_byte(fd, timeout=3.0)
    except TimeoutError:
        pass
    seq = 1
    off = 0
    while off < size:
        chunk = data[off:off + 1024]
        padded = chunk + b"\x1a" * (1024 - len(chunk))
        blk = bytes([STX, seq & 0xFF, (~seq) & 0xFF]) + padded
        c = crc16(padded)
        blk += bytes([c >> 8, c & 0xFF])
        for _ in range(10):
            write_all(fd, blk)
            ack = read_byte(fd)
            if ack == ACK:
                break
            if ack != NAK:
                raise RuntimeError(f"block {seq}: unexpected byte {ack:#x}")
        else:
            raise RuntimeError(f"block {seq} not ACKed")
        off += len(chunk)
        if off % (256 * 1024) < 1024:
            print(f"\r  {off}/{size}", file=sys.stderr, end="", flush=True)
        seq += 1
    print(file=sys.stderr)
    for _ in range(2):
        write_all(fd, bytes([EOT]))
        ack = read_byte(fd)
        if ack == ACK:
            break
        if ack != NAK:
            raise RuntimeError(f"EOT: unexpected byte {ack:#x}")
    print(f"sent {size} bytes -> {remote} md5={hashlib.md5(data).hexdigest()}")
    return size


def recv_file(fd, remote, local):
    write_all(fd, b"sx " + remote.encode() + b"\r\n")
    # Request CRC mode until header arrives
    size = None
    name = ""
    header = None
    for _ in range(20):
        write_all(fd, bytes([CRC_REQ]))
        try:
            first = read_byte(fd, timeout=3.0)
        except TimeoutError:
            continue
        if first != SOH:
            continue
        rest = read_exact(fd, 132)
        seq, nseq = rest[0], rest[1]
        body, crcbytes = rest[2:130], rest[130:132]
        if seq != 0 or nseq != 0xFF or crc16(body) != (crcbytes[0] << 8 | crcbytes[1]):
            write_all(fd, bytes([NAK]))
            continue
        header = body
        parts = body.split(b"\0")
        name = parts[0].decode(errors="replace")
        size = int(parts[1]) if len(parts) > 1 and parts[1] else None
        break
    if header is None:
        raise RuntimeError("no header block from device")
    write_all(fd, bytes([ACK, CRC_REQ]))
    out = bytearray()
    expect = 1
    eot_seen = False
    while True:
        t = read_byte(fd)
        if t == EOT:
            if eot_seen:
                write_all(fd, bytes([ACK]))
                break
            eot_seen = True
            write_all(fd, bytes([NAK]))
            continue
        if t == CAN:
            raise RuntimeError("device aborted transfer")
        dlen = 128 if t == SOH else 1024 if t == STX else None
        if dlen is None:
            write_all(fd, bytes([NAK]))
            continue
        rest = read_exact(fd, dlen + 4)
        seq, nseq = rest[0], rest[1]
        body, crcbytes = rest[2:2 + dlen], rest[2 + dlen:4 + dlen]
        if crc16(body) != (crcbytes[0] << 8 | crcbytes[1]) or nseq != (~seq & 0xFF):
            write_all(fd, bytes([NAK]))
            continue
        if seq == expect:
            out += body
            expect = (expect + 1) & 0xFF
        write_all(fd, bytes([ACK]))
    if size is not None:
        out = out[:size]
    with open(local, "wb") as f:
        f.write(out)
    print(f"received {len(out)} bytes <- {remote} md5={hashlib.md5(bytes(out)).hexdigest()}")
    return len(out)


def wait_prompt(fd, timeout=15.0):
    """Wait for the native shell prompt.  The shell child opens the
    ACM transport lazily after gadget enumeration; bytes written
    before that are lost, so sync on the banner/prompt first."""
    deadline = time.time() + timeout
    buf = b""
    while time.time() < deadline:
        r, _, _ = select.select([fd], [], [], 0.5)
        if r:
            try:
                chunk = os.read(fd, 65536)
            except BlockingIOError:
                continue
            if chunk:
                buf += chunk
                if b"bare-sh> " in buf:
                    return
    raise TimeoutError("no bare-sh> prompt (shell transport not open?)")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("send", "recv"):
        p = sub.add_parser(name)
        p.add_argument("--dev", default="/dev/ttyACM0")
        p.add_argument("src")
        p.add_argument("dst")
    args = ap.parse_args()
    fd = open_dev(args.dev)
    try:
        write_all(fd, b"\r\n")
        wait_prompt(fd)
        if args.cmd == "send":
            # Trigger device receiver: send the rx command line first.
            # (No input flush afterwards: the device's first 'C' would
            # be discarded; send_file waits for it.)
            write_all(fd, b"rx " + args.dst.encode() + b"\r\n")
            send_file(fd, args.src, args.dst)
        else:
            recv_file(fd, args.src, args.dst)
    finally:
        os.close(fd)


if __name__ == "__main__":
    main()
