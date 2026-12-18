#!/usr/bin/env python3
"""Print build-time identity and BIP39 fingerprint words for a boot image.

Works on any Android boot image with the ANDROID! header (kern bare
dev/release, recovery, or the ROM's Android boot.img).  Mirrors
device_verify.c / device_verify_words4() so the values printed by the
image build (or computed from an Android boot.img) match Analyze Device
for the flashed boot/recovery partition:

  file sha256      sha256(the .img file on disk)
  logical sha256   sha256(header page || kernel bytes || ramdisk bytes)
                   (page padding and partition tail excluded; what the
                   device shows as Boot/Recovery (logical))
  logical words    two independent 24-bit slices -> four BIP39 words
                   (~44 bits), same as device_verify_words4()
"""
import hashlib
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORDLIST = ROOT / "kern/components/libwally-core/upstream/src/data/wordlists/english.txt"


def load_words():
    try:
        words = [w.strip() for w in WORDLIST.read_text().splitlines() if w.strip()]
    except OSError as exc:
        print(f"  !! cannot read BIP39 wordlist {WORDLIST}: {exc}")
        return None
    if len(words) != 2048:
        print(f"  !! BIP39 wordlist has {len(words)} words (expected 2048)")
        return None
    return words


def words4(sha, words):
    out = []
    for i in range(2):
        p = sha[3 * i:3 * i + 3]
        val = (p[0] << 16) | (p[1] << 8) | p[2]
        out.append(words[(val >> 11) & 0x7FF])
        out.append(words[val & 0x7FF])
    return " ".join(out)


def inspect(path, words):
    img = Path(path).read_bytes()
    print(f"image fingerprint: {path}")
    print(f"  file sha256:    {hashlib.sha256(img).hexdigest()}")
    if img[:8] != b"ANDROID!" or len(img) < 64:
        print("  !! not an ANDROID! boot image")
        return 1
    ksize, _, rsize, _, _, _, _, psize = struct.unpack_from("<8I", img, 8)
    if not psize or (psize & (psize - 1)) or psize > 8192 or not ksize:
        print(f"  !! invalid boot image layout (page_size={psize}, kernel_size={ksize})")
        return 1
    kpages = (ksize + psize - 1) // psize
    roff = psize + kpages * psize
    kernel = img[psize:psize + ksize]
    ramdisk = img[roff:roff + rsize]
    logical = hashlib.sha256(img[:psize] + kernel + ramdisk).digest()
    print(f"  layout:         page_size={psize} kernel={ksize} ramdisk={rsize}")
    print(f"  logical sha256: {logical.hex()}")
    if words:
        print(f"  logical words:  {words4(logical, words)}")
    return 0


def main():
    if len(sys.argv) < 2:
        print(f"usage: {Path(sys.argv[0]).name} <boot.img> [...]", file=sys.stderr)
        return 2
    words = load_words()
    rc = 0
    for p in sys.argv[1:]:
        rc |= inspect(p, words)
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
