# Agent notes

Read `docs/status.md` first (session start, what works, what is next),
then `docs/design.md` and the detail document for the area you touch.
Dated records live in `docs/archive/`; `status.md` §8 is the live branch
map and rollback point.

Hard rules:

* Target is the LG Nexus 5: ARMv7-A, hard-float, Linux 3.4, static binary.
* Never flash `boot`.  Dev images are `fastboot boot`; the delivered image
  is written to `recovery`.
* Start kern only from a complete power-off with the USB cable
  disconnected (design §10) — never from warm/panic/charger-boot
  transitions out of Android (unknown modem/memory state).
* No network stack, Wi-Fi, Bluetooth or cellular code.  NFC is the only
  wireless interface.
* No Python or MicroPython on the target.  Camera/NFC are C
  components/threads.
* Settings/PIN live in `/data/kern` as in Krux; never persist seeds or
  plaintext secrets.  Scrub secret buffers (§7 of `status.md` for what is
  still missing).
* Standard Bitcoin uses SHA256; XBT uses BLAKE2b block/PoW with the same
  tagged-SHA256 unified sighash.  Validate the 166 vectors first, and do
  not invent XBT constants.
* The standard sealed image hides `adbd`; use `start-adb`/`start-serial`.
* Copy only necessary components from `../krux-nexus`; record the source
  commit and deviations in `components/<name>/README.md`.
* Build products go under the selected target's
  `artifacts/{build,deps,tests}` (`KERN_NEXUS_TMP`, default
  `${TMPDIR:-/tmp}/kern-nexus`), never as loose scratch in the
  checkout.  `--clean` removes only those three generated roots and
  preserves sibling artifacts below the target's `artifacts/`.
  `kern/components/cUR` takes `BUILD=` for the same reason.
  Exception: published final images live at
  `artifacts/kern-nexus-{dev,release}.img` (bare variants:
  `kern-nexus-bare-{dev,release}.img`) via the integrated publish
  step in `scripts/build-image-{recovery,bare}.sh` (each publish
  overwrites the previous image; no rotation/archiving).
* Heavy development: build the kernel with WIPE disabled
  (`scripts/build-kernel.sh --no-wipe` or `KERN_WIPE=0`) so test-loop
  reboots/power-off requests can't trigger the wipe power-off path.
  Wipe-enabled is the release default; ship only those images.

Build and test:

```sh
bash scripts/build-all.sh            # kernel, mbedTLS, zlib, kern, camd, images
bash scripts/test.sh                 # host suites (sighash, SeedKeeper, cUR, QR, core)
bash scripts/build-cur-tests.sh      # cUR alone (built from a copy in /tmp)
```

Device loop, camera/NFC control sockets, and known UI-verification
pitfalls are in `docs/status.md` (§0, §4) and `docs/build.md`.
