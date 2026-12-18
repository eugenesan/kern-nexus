# Agent notes

Read `docs/status.md` first (session start, what works, what is next),
then `docs/design.md` and the detail document for the area you touch.
Dated records live in `docs/archive/`; `status.md` §8 is the live branch
map and rollback point.

Hard rules:

* Target is the LG Nexus 5: ARMv7-A, hard-float, static binary.  Kernels
  are built from the shared `../linux` tree (`KERNEL_TREE`): **7.3**
  (`qcom-msm8974-7.3.y-wipe`) is the main working/default kernel;
  **6.16** (`qcom-msm8974-6.16.y-wipe`) and **3.4**
  (`airgap-cam-wipe`) are retained for now.  Switch the shared
  checkout's branch to match `--kernel` (the build scripts validate
  this).  There is no in-tree `linux/` submodule any more.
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
  `kern-nexus-bare-{dev,release}.img` — those canonical bare names
  are the **7.3** images; 6.16/3.4 publish
  `kern-nexus-bare-{6.16,3.4}-{dev,release}.img`) via the integrated
  publish step in `scripts/build-image-{recovery,bare}.sh` (each
  publish overwrites the previous image; no rotation/archiving).
* Heavy development (3.4): build the kernel with WIPE disabled
  (`scripts/build-kernel.sh --no-wipe` or `KERN_WIPE=0`) so test-loop
  reboots/power-off requests can't trigger the wipe power-off path.
  The 6.16/7.3 kernels carry the early-boot wipe in both dev and
  release configs (`scripts/build-kernel-modern.sh` forces it);
  dev images are only ever `fastboot boot`ed, never flashed.
  Wipe-enabled is the release default; ship only those images.

Build and test:

```sh
bash scripts/build-all.sh            # kernel, mbedTLS, zlib, kern, camd, images
bash scripts/test.sh                 # host suites (sighash, SeedKeeper, cUR, QR, core)
bash scripts/build-cur-tests.sh      # cUR alone (built from a copy in /tmp)
```

Device loop, camera/NFC control sockets, and known UI-verification
pitfalls are in `docs/status.md` (§0, §4) and `docs/build.md`.
