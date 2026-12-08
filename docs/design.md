# kern-nexus — design

**Status:** working design, updated 2026-12-06 (renamed from the
blueprint; the original is preserved by git history and its dated plans
are in `docs/archive/`).  The port runs on the device: display/touch, QR
scanning and camera entropy (AE/AF, manual controls), NFC SeedKeeper (all
six card features, secure channel) and the unified opt-in sighash in the
PSBT path.  The shipped camera is still the external `camd` process
(Stage 1 in-process exists behind a build flag; the front-camera path is
untested — see §6).  Read [status.md](status.md) for today's state, the
session-start rules and the next tasks.  Detailed material is split into:

| document | contents |
|---|---|
| [status.md](status.md) | current state, session start, known gaps, decisions, next tasks, branch map |
| [build.md](build.md) | toolchain, kernel, kern build, ramdisk/image, TWRP modes, flash/deploy |
| [hardware.md](hardware.md) | measured device nodes, display/input/power, camera, NFC wiring |
| [bitcoin.md](bitcoin.md) | unified opt-in sighash (corrected), SeedKeeper, Krux parity, upstream adoption |
| [kernel.md](kernel.md) | kernel branch, build config, power-off wipe, `k_run`/`k_next` |
| [camera.md](camera.md) | camera_V2/CPP buffer ownership, y-only path, teardown, diagnostics |
| [archive/](archive/) | dated records: bring-up plan, safe points, Stage 1 experiment, 2026-12-06 review, portability assessment, old session prompt |

---

## 1. What `kern-nexus` is

`kern-nexus` runs **kern**, a C Bitcoin signer, on the LG Nexus 5
(`hammerhead`, MSM8974, ARMv7-A Cortex-A15) as a single statically linked
Linux binary.  It is the C counterpart of the Krux port in `../krux-nexus`.

There is no Android userspace, no Python, no MicroPython, no network stack
and no persisted seed/plaintext storage in the delivered image.  The only external
I/O is:

* the **BCM2079x NFC** reader for JavaCard APDUs (SeedKeeper / Satochip /
  TapSigner);
* the **camera** for QR codes and camera entropy;
* the **display, touch and keys**;
* optional **adb/UART** for development and recovery, off in the sealed
  image.

The target use is an air-gapped signer, not a general-purpose phone.

## 2. Source layout

```
kern-nexus/
  kern/                 upstream kern (C, LVGL, libwally-core, cUR, k_quirc)
  components/           target components: nexus5 platform, camera, nfc,
                        seedkeeper, init-stub (boot/ramdisk), linux (kernel
                        patches/profiles/builder), unified-sighash (vector generator)
  scripts/              build, image and deploy wrappers + host helpers
  linux/                kernel tree (submodule, airgap-cam-wipe)
  artifacts/            TWRP template (tracked) + published images (gitignored)
  docs/                 this guide and the detail documents
```

`kern/` is a nested git checkout, not a copy.  Keep port changes in
`components/` where possible; changes inside
`kern/` must be small and maintainable as patches or a branch.

Build products never land in the checkout: `KERN_NEXUS_BUILD`
(`/tmp/kern-nexus`) holds the binaries, images, the init stub, cUR's
objects (`BUILD=` override in its Makefile) and the host test binaries.
The 166-vector unified-sighash host test lives in kern's core suite
(`kern/main/core/test/`); `components/unified-sighash` keeps only the vector generator.
`components/init-stub` is boot/ramdisk glue (init stub, ramdisk
builder, boot-image packer), not a kern component.  `components/camera/re/` is a
git-ignored local RE archive and never part of the build.

## 3. Boot and delivery architecture

The delivered image is written to the **recovery** partition
(`/dev/block/mmcblk0p20`) and started from the bootloader.  **Never flash
`boot`.**  The boot partition stays untouched, so the phone can always be
returned to Android/recovery.

The image is TWRP 3.7.0's ramdisk plus:

* TWRP binary renamed to `/sbin/recovery.stock`;
* a symlink `/sbin/recovery -> recovery.stock` (TWRP's sideload child
  hardcodes that path);
* `/sbin/kern-init`, the init stub, installed as the `kern` service;
* a disabled `kern-firmware` service for `start-kern`;
* `/sbin/start-kern`, `/sbin/start-adb`, `/sbin/start-serial`;
* `/system/bin/sh -> /sbin/sh`, because TWRP's `system()` needs it;
* the kern binary, `camd`, the CPP firmware and the assets in `/opt/kern`
  (standard image), or the development copy in `/data/kern` (development
  image);
* the camera CPP firmware in `/lib/firmware`.

TWRP's init remains PID 1, so mounts and USB come up normally.  The stub
decides which payload runs:

| image | plain boot | volume-up | from TWRP/adb |
|---|---|---|---|
| **standard** (shipped) | TWRP, adb **off** | kern | `start-kern` |
| **development** | kern | TWRP | `start-kern` / deploy |

The **sealed** build (`KERN_SEAL=1`) hides `/sbin/adbd` as
`/sbin/adbd.off` in every stub path.  `start-adb` restores it;
`start-serial` gives a root shell on `ttyHSL0` (115200 8N1), which is the
fallback when adb is unavailable.

`start-kern` must **stop TWRP and wait for the `recovery` process to
disappear** before starting kern.  `ctl.stop` is asynchronous; starting the
payload too early leaves TWRP and kern sharing the panel.  TWRP's sideload
needs adbd **off**; use Advanced → ADB Sideload from a fresh boot, not
`start-adb`.

The image is **gzip**; the stock bootloader only unpacks gzip for a
partitioned image, and XZ is not used at all.
The kernel is `zImage-dtb`; a plain `zImage` has no DTB and will not boot.
Full procedure: [build.md](build.md).

## 4. Port architecture

`components/nexus5/` builds the same kern application sources as the simulator,
with a different platform layer:

| kern dependency | ESP32-P4 implementation | nexus5 implementation |
|---|---|---|
| display | LCD panel + LVGL port | LVGL `LV_USE_LINUX_FBDEV` on `/dev/graphics/fb0`, plus the MSM pan/commit path |
| touch/keys | GT911/FT5x06 + GPIO | LVGL `LV_USE_EVDEV`; `/dev/input/event1` touch, `event2` keys |
| camera | `esp_video` + PPA | `components/camera` (MSM V4L2/ION/CPP) as a separate `camd` process; `app_video_*` bridge in `components/nexus5` |
| NFC | none | `components/nfc` (BCM2079x NCI/ISO-DEP/APDU) |
| NVS/flash | ESP NVS/SPIFFS | `/data/kern/nvs`, `/data/kern/flash` (same policy as Krux) |
| FreeRTOS | ESP-IDF | `pthread` shims (the simulator's `esp_idf_stubs`) |
| power/battery | PMIC/BSP | sysfs: backlight, battery, charger, `reboot(2)` |
| update | ESP OTA | disabled; the image is replaced through recovery |
| network | ESP32-C6 (held in reset) | none; kernel built without Wi-Fi/BT/cellular |

The simulator's `simulator/platform/esp_idf_stubs/` is the reference for
FreeRTOS/NVS/ESP API shims.  Copy only the pieces the target needs.  Do not
link SDL2, ESP-IDF, the ESP `video`/`sd_card`/BSP components, or any
network stack into the target.  Two port specifics worth knowing: upstream
`secure_boot.c` (eFuse/flash/OTA) is excluded and the simulator stand-in
linked instead, and `bsp_display_start()` resets the fbdev panel page
before LVGL maps the framebuffer so a stale recovery page never shows.

Build a **single static binary** with `arm-linux-gnueabihf-gcc`, hard-float,
ARMv7-A/NEON, Linux 3.2 ABI (`-static -pthread`).  Disable
`HAVE_GETRANDOM` in libwally-core: the 3.4 kernel has no `getrandom(2)`.
`kern_wally.c` already installs the secure allocator; keep it.

The port layer must provide the interfaces in `main/CMakeLists.txt`:
`bsp_display_*`, `bsp_pmic_*`, `bsp_i2c_*`, `app_video_*`, `esp_*`,
FreeRTOS, NVS, SPIFFS-like storage, `sd_card` (or a stubbed, hidden
implementation).  See [hardware.md](hardware.md) for the exact nodes and
[build.md](build.md) for the CMake/toolchain setup.

## 5. Hardware map (measured; details in hardware.md)

| resource | path / value |
|---|---|
| display | `/dev/graphics/fb0`, 1080×1920, 32 bpp, **stride 4352**, triple-buffered |
| display refresh | `FBIOPAN_DISPLAY` + MSM `MSMFB_DISPLAY_COMMIT` |
| touch | `/dev/input/event1`, `ABS_MT_*`, X 0–1079, Y 0–1919 |
| keys | `/dev/input/event2` (`KEY_VOLUMEUP`, `KEY_VOLUMEDOWN`, `KEY_POWER`) |
| backlight | `/sys/class/backlight/lm3630/brightness` (max in `max_brightness`) |
| battery/charger | `/sys/class/power_supply/battery`, `.../usb`, `.../ac` |
| camera | `/dev/video*`, `/dev/v4l-subdev*`, `/dev/ion` |
| NFC | `/dev/bcm2079x` (I2C 0x77, BCM20793M), ioctls `0xFA01`–`0xFA07` |
| UART | `ttyHSL0`, 115200 8N1, host `/dev/ttyUSB0` |
| recovery partition | `/dev/block/mmcblk0p20` |
| system/cache/userdata | `mmcblk0p25`, `p27`, `p28` |

## 6. Camera (details in hardware.md and components/camera)

The camera is a C component, not a Python daemon.  Today it runs as a
small static binary, `camd`, spawned by the port layer; the bridge in
`components/nexus5/platform/app_video_camera.c` reads Y8 frames from its socket
and exposes the `app_video_*` functions kern already calls:

```c
esp_err_t app_video_init_once(i2c_master_bus_handle_t ignored);
esp_err_t app_video_start(app_video_frame_operation_cb_t cb, int core);
esp_err_t app_video_stop(void);
bool app_video_is_ready(void);
bool app_video_is_streaming(void);
```

The sensor runs the processed preview at Y8 **960×1280** (the binned
1640×1232 mode).  The bridge hands that frame to kern unchanged: the
scanner crops/scales the Y plane on the CPU and the preview is an `L8`
image, because the Nexus 5 has no PPA.  Do not change the geometry just to
satisfy 800×800 (the entropy page crops 800×800 from it 1:1).

The source is `../krux-nexus/cam/camd.c` (4,758 lines) plus its headers and
`cam/fw/cpp_firmware_v1_2_0.fw`.  The CPP firmware is 16 KB and must be
staged into `/lib/firmware`; never copy a file onto itself with `O_TRUNC`.
The kernel loads it through `request_firmware`/the MSM CPP driver.

**Current shape.**  `camd` is a static binary in `/opt/kern`, spawned at
boot by `app_video_init_once`, serving frames request/response on
`/data/kern/camd.sock` (one Y8 copy per frame), controls on
`camd-ctl.sock`, plus a shared-memory publish for the supervisor.  The
AE/AF controller is in the bridge, not in camd: it seeds the exposure
from camd's cached sensor state, waits after each change, requires two
same-side measurements, and holds the exposure for a user-requested
sweep.  camd reports the sweep flag and applies exposure/gain/luma.

**In-process (Stage 1, default OFF).**  With `KERN_CAMERA_IN_PROCESS=ON`
camd is linked into the kern binary and exec'd as a `--camd` child;
sockets and frame format are unchanged, and in-process camd compiles with
`KRUX_RELEASE=1` (no dump paths) with its runtime log capped at 256 KiB.
Stage 2 (direct calls, zero-copy publish) is still future work.  Risks:
losing fault isolation, fragile pipeline restart, blocking ioctls on the
wrong thread, and losing the standalone logs.  Gains: one binary, no
socket permissions, no per-frame copy.  Details:
[status.md](status.md#5-camd-inside-the-kern-binary-stage-1-done-stage-2-optional)
and [build.md](build.md#3-kern-the-c-binary).

**Front camera (MT9M114B) — lab path only.**  camd can be launched with
`front` argv: the kernel's `mt9m114b` driver programs the sensor itself,
so camd sends only init/resolution/start-stream config ioctls
(`front_cmd_count=0`).  The shipped launch is always `rear`.  A live
front-camera attempt on 2026-12-06 watchdog-rebooted the device (see
`status.md` §2 and `hardware.md` §5.5), so treat this path as untested
until it is diagnosed in isolation.

Keep the stream continuous; long pauses and restarts while streaming are
the fragile path.  See [hardware.md](hardware.md#camera).

## 7. NFC and SeedKeeper (details in hardware.md and bitcoin.md)

The BCM2079x transport is seven ioctls on `/dev/bcm2079x`; the chip speaks
NCI.  The kernel driver delivers **one whole framed packet per read()**:

```
byte 0   HCIT type 0x10 (NFC)
byte 1   MT | PBF | GID
byte 2   OID
byte 3   payload length
byte 4+  payload
```

The bring-up sequence and the vendor's exact `SET_CONFIG` payloads are in
`../krux-nexus/krux/src/nfc.py` and `docs/nfc-transport.md`.  Port that
sequence to C; the Python file is the protocol reference, not a runtime
dependency.  The chip's firmware is already in place; the `.ncd` blobs are
kept only for recovery/reference.

`SeedKeeper` is a JavaCard applet.  Port `krux/src/krux/seedkeeper.py` (plain
APDUs, PIN, secret headers, import/export) and, if required,
`seedkeeper_sc.py` (secure channel).  The secure channel uses secp256k1
ECDH, HMAC-SHA1, AES-128-CBC; libwally-core and mbedTLS provide those.
Keep the AID, status words and wire formats byte-compatible with
SeedSigner/SeedKeeper.  Details and test plan: [bitcoin.md](bitcoin.md).

The applet layer is transport-neutral (`seedkeeper_transport.h` APDU
vtable with an optional `reactivate` hook; secure channel behind
`SEEDKEEPER_SECURE_CHANNEL`, raw ECDH x from `kern_ecdh_raw_x()` in the
libwally component).  `components/nfc/nfc.c` dispatches reader lifecycle
calls to a backend — BCM2079x/NCI is the shipped backend, PN532 is a
documented stub.  Upstream-adoption notes: [bitcoin.md](bitcoin.md#5-upstream-adoption-and-other-nfc-readers).

## 8. Unified opt-in sighash — corrected specification

The unified opt-in is an **additional** mechanism, not a replacement for
SHA256.  Standard Bitcoin keeps SHA256d/BIP143/BIP341.  XBT ("blake2b
Bitcoin") changes the **block header / proof of work** to BLAKE2b and
activates the unified sighash at the same buried deployment
(`Blake2bHeight`); the unified signature hash itself is still
`TaggedHash("UnifiedSighash", ...)` with SHA256.

Both block structures and both signing paths coexist.  The SeedSigner fork
(`/home/user/Develop/src/krux-mobile/seedsigner`, branch
`privkeio/unified-sighash`, embit pin `5f700aa`) is the clean reference: it
has the 166 vectors, Knots interop, CVE-2020-14199 and the full UI flow.
Re-port from there rather than carrying the Krux patch forward.

The reference implementations are:

* `krux/vendor/embit` branch `unified-sighash-v0.8.1`, commits
  `fff7ffa..de0e363`;
* `krux/src/krux/sighash.py` (Krux's selection/validation UI policy);
* `krux/vendor/embit/tests/tests/data/unified_sighash.json` and
  `test_unified_sighash*.py` (vectors and negotiation tests).

Port it into `libwally-core` as a transaction/PSBT API, add a C vector test,
then wire kern's PSBT review/signing to show and use the opt-in.  The full
message layout, validation rules, cache invariants and libwally design are
in [bitcoin.md](bitcoin.md).  This is the highest-risk work: get the vectors
byte-identical before touching hardware.

## 9. Kernel and memory wipe

The kernel is the same hammerhead 3.4 CAF fork used by `krux-nexus`, branch
`airgap-cam-wipe` (five topic commits on `origin/lineage-23.2`; see
`status.md` §8 for the map).  It carries the camera/CPP fixes, the
kernel-only power-off wipe, USB gadget/adb fixes and the hammerhead board
fix (volume-key `master-en` plus panic restart; `msm-pm8941.dtsi` stays
upstream).  The kernel is **GZIP** — no XZ, no KernelSU, no kexec.  Build
it with `lineageos_hammerhead_defconfig` and the air-gap profile; use
`zImage-dtb`.  The kernel camera changes are documented in
[camera.md](camera.md).

The wipe is **kernel and RAM only**:

1. `sys_reboot(LINUX_REBOOT_CMD_POWER_OFF)` writes a magic/CRC marker at
   `0x100F0000` in the persistent-RAM tail and restarts with reason
   `recovery` (IMEM `0x77665502`).
2. The next boot sees the marker at `mem_init()`, wipes every free page,
   and powers off from `kernel_init()` before userspace starts.
3. The marker is cleared at that power-off.  There is no NAND/BCB write.

For kern-nexus this has two layers:

* **`k_run`** — the running kern process: `explicit_bzero()` its heap,
  framebuffer/scanout, camera buffers and NFC/APDU buffers before requesting
  power-off.  The kernel's free-page wipe does not cover reserved memory.
* **`k_next`** — the next boot's early kernel: the marker-driven free-page
  wipe described above, before any userspace exists.

If `k_run`/`k_next` are meant as two separate binaries or boot slots rather
than these two phases, say so and this section will be renamed.  Full
design, limits and recovery caveats: [kernel.md](kernel.md).

**Bootloop caveat:** after a wipe the charger or a normal power-on boots the
**boot partition**.  If Android there is broken (`/system/bin/init`
missing), the phone bootloops in Android, not in this firmware.  Enter the
bootloader (Volume Down + Power), select Recovery, or repair Android.

## 10. Bare variant (no TWRP)

The same tree also builds a bare image: experiment kernel + minimal
initramfs whose `/init` is kern itself (in-process camd), no TWRP and
no userspace.  Kern-as-PID1 mounts proc/sysfs/devtmpfs/debugfs itself
(`mount(2)` syscalls; the kernel is built with `CONFIG_DEVTMPFS=y`
for this variant via a filtered keep-list copy — the shipped kernel
keeps it off), bridges `/dev/graphics/fb0`, auto-reaps children, and
forks the firmware servant plus (dev builds) a serial shell before
any threads start.  Build/boot commands: [build.md](build.md);
current state: [status.md](status.md).

* **Firmware**: the CPP blob is embedded at `/lib/firmware` in the
  initramfs and served by kern's firmware servant over sysfs
  (netlink `FIRMWARE=` mapping — without it, `request_firmware` waits
  out the 60 s uevent timeout and camd's stream-on ACK deadline
  lapses; see [camera.md](camera.md)).
* **Start gate**: hold Vol+ during the 8 s window after PID1 setup to
  start kern; otherwise plain restart to the boot partition (Android
  when the image is installed in recovery).  `kern_bare.autostart=1`
  skips it (dev cycles).  The bootloader control block is cleared at
  PID1 setup, on the gate-timeout/Android-exit paths, and by the
  kernel in `wipe_poweroff()` — without that, a stale `boot-recovery`
  BCB loops recovery boots forever.
* **Persistence**: `/data` is the cache partition by default
  (`kern_bare.persist=cache|userdata|ramfs`; never auto-formats,
  falls back to ramfs).
* **Shell**: dev builds carry the native serial CLI plus a busybox
  sub-shell (`sh` command); release builds
  (`KERN_BARE_SHELL=OFF`) have no shell at all and accept no serial
  input.  Debugfs follows the shell: mounted only in shell builds
  (`#ifdef KERN_BARE_SHELL` in PID1 setup).  The clock debugfs code
  stays compiled in (`CONFIG_DEBUG_FS`) in both variants — with no
  mount and no shell, it is simply unreachable in release.
* **Modem posture**: the modem Hexagon (MPSS) is never started in kern
  contexts — both kernels compile `CONFIG_MSM_PIL_MSS_QDSP6V5` out, so
  no firmware is ever requested, the core stays in RPM-held reset with
  its clocks gated, and it cannot master DDR.  Verified by clock
  debugfs from a true cold boot (all modem clocks `rate=0 enable=0`
  while camera clocks run) after a clean Android shutdown transition
  as well.  EFS (`modemst1/2`) and the `radio` FAT partition are never
  touched by kern.  Full assessment:
  [research/hardening-kern-nexus5.md](research/hardening-kern-nexus5.md).
* **Signer unit vs dev platform**: most devices will run kern as a dev
  platform with Android intact (the recovery variant is dev-only;
  the bare variant boots alongside Android).  A *signer* unit --
  one trusted with real funds -- should be a dedicated device:
  bare release flashed to `recovery`, Android neutralized (empty
  `boot` partition; see the hardening research), no seed backups in
  `/data` (SeedKeeper card only).  Deviation from this is a
  documented, accepted risk on dev units, not a supported signer
  configuration.  (Automated neutralization may come later.)
* **Trust limits**: hammerhead's bootloader cannot verify the
  recovery image, and there is no hardware secret.  Consequences,
  stated plainly: anti-phishing words (per-device HMAC secret) prove
  only that the firmware knows this unit's secret -- useful against
  casual impersonation in a restricted environment (e.g. another
  household device), worthless against a swapped firmware on an
  untrusted unit, which can read the same secret and show the
  expected words.  Likewise the PIN failure counter cannot survive
  an attacker who copies the whole `/data/kern` state.  External
  checks (host-verified image hash at flash time, SeedKeeper pairing
  (§11)) are the compensating controls; see
  [research/kern-nexus-security-audit.md](research/kern-nexus-security-audit.md).
* **Boot hygiene — start kern only from complete power-off**: power off
  fully and disconnect the USB cable, wait ~10 s, then power on (the
  cable matters: attaching USB while off boots Android's charge
  daemon, i.e. the Android kernel, before anything else).  Do not
  transition into kern from a running or crashed Android session
  (panic/watchdog warm reboot, charger boot): the modem's state across
  those boundaries is not the verified cold-boot state above (clocks
  gated, core in reset), and a previously started MPSS would retain
  DDR access until reset.  Clean transitions through LK (adb reboot
  to recovery/fastboot after Android's orderly shutdown) are fine —
  the shutdown stops the modem — but cold power-off is the only entry
  with no prior OS state at all.

## 11. Sealed data store, PIN and card pairing

Optional PIN-sealed encryption of kern's persistent state, plus the
multi-card SeedKeeper pairing model.  Implementation:
`components/nexus5/platform/sealed_store.{c,h}` (outer),
`components/argon2d/` (KDF), PIN integration in
`kern/main/core/pin.c`, pairing in
`kern/main/pages/seedkeeper/seedkeeper_page.c` and
`components/seedkeeper/`.

### Sealed store

When enrolled, kern state (the simulator NVS and flash dirs) is
stored as one AES-256-GCM bundle in `/data/kern/sealed/store.kdb`
with a 128-byte plaintext header `store.hdr`: version, Argon2d
parameters, per-install salt, boot-image identity at seal time,
attempt counter, bundle length and PIN split position.  Every
header field except the attempt counter is GCM AAD, so the counter
can be incremented without the key; tampering with any other field
fails the tag check at unlock.

Key derivation (enrollment defaults: 512 MiB, 3 passes, 4 lanes,
measured ~7-8 s per unlock on the Nexus 5):

```
key = SHA256( Argon2d(PIN, salt) || device_secret || image_identity )
```

* `device_secret` is the per-device random `efuse_hmac.key` (KEY5
  simulator slot) -- bootstrap plaintext, below.
* `image_identity` binds the store to the flashed image kern booted
  from: SHA256 over the Android header page || kernel || ramdisk
  (page-aligned sections) of the matching boot (p18/p19) or recovery
  (p20) partition, matched against the ramdisk `/kern_manifest`
  (kernel, kern-binary and firmware hashes; the executing kern
  binary must also match the manifest, so a same-kernel trojan
  ramdisk changes the identity).  A `boot-recovery` BCB breaks ties
  between partitions.  Temp boots (`fastboot boot`) fall back to
  SHA256(manifest triple || own-executable hash), source TEMP.
* **Release builds refuse sealed unlock from a TEMP source**
  (`#ifndef KERN_DEV_FILES`): the running code is not the flashed
  image.  Dev builds allow TEMP so the fastboot-boot loop works.

Boot flow: if a store exists, the state dirs redirect to volatile
`/run/kern/{nvs,flash}` and only bootstrap files are copied in
pre-unlock.  PIN entry derives the key from the header salt,
parameters and identity; PIN correctness *is* the GCM tag check --
there is no separate verifier in sealed mode.  Each failed attempt
increments the header counter; at 10 the store crypto-erases
(sealed files deleted, BCB `--wipe_data` armed for next boot).  A
reseal thread re-encrypts changed state every 10 s (snapshot by
mtime/size) under the session key, and syncs refreshed bootstrap
files back to the plaintext dir; plain reseals keep the header
identity untouched.  On unlock under a *different* current image
identity (firmware update, or dev-enroll then flashed release) the
bundle is first opened under the header identity, then the key is
re-derived under the current identity and the bundle resealed --
identity migration, no re-enrollment needed.

Bootstrap plaintext (never sealed, mode 0600 under
`/data/kern/nvs/`): `efuse_hmac.key` (device secret -- derivation
and words input) and `urandom.seed` (entropy pool seed) are excluded
from the bundle; `efuse.sim` and `efuse_hmac_key4.key` (simulator
burned-block state) are inside the bundle and additionally synced
back to the plaintext dir at reseal (boot copies them
`/data -> /run` when present, so early init sees the same state a
future unenroll would restore).  Enrollment zero-wipes the
plaintext dirs except `efuse_hmac.key`/`urandom.seed`.

Enrollment is a **bare dev-shell** operation (release builds have
no shell -- enroll dev-side first; the flashed release migrates
identity at first unlock):

```
bare-sh> sealstore      # echo-off PIN prompt; seals, wipes plaintext
bare-sh> unsealstore    # dev recovery: restores plaintext dirs, removes store
```

`unsealstore` applies neither the release/TEMP refusal nor the
attempt limit (it is a shell-only recovery path) -- treat the dev
shell as trusted.  Actual wallet secrets never enter the bundle:
they stay on the SeedKeeper card behind its own PIN (tier 0); the
bundle carries PIN verifiers, settings, pairing records and the
like.

### PIN and anti-phishing words (sealed mode)

Split-PIN (Coldcard-style): after the first 3 digits (fixed split
for PINs of 4+ chars, stored in the header) the PIN page shows two
BIP39 words plus an identicon derived as
`HMAC(KEY5, SHA256(prefix) || image_identity || seal_salt)`
(first 22 bits = two 11-bit BIP39 indices).  The words bind the
device secret, the sealed install salt, the *current* boot image
and the entered prefix, so they change across a firmware update
(the first unlock migrates the store, § above) and on a swapped
unit.  Trust limits are unchanged (§10): they prove only that this
firmware knows this unit's bootstrap secret -- useful against a
casual impersonator in a restricted household setting, worthless
against a swapped firmware on an untrusted unit, which can read the
same secret.  Residuals specific to the sealed store: restoring a
whole `/data/kern` snapshot rolls the attempt counter back with the
bundle, and a temp-boot trojan is undetectable in principle (the
release TEMP refusal plus cold-start discipline are the controls).

While sealed, the storage-encryption upgrade migration is skipped
(the bundle is the encryption layer; `session_lock.c`), and Disable
PIN in PIN Settings is refused with an error (erasing the verifier
would falsely claim the PIN is gone while the sealed store still
demands it).  PIN lifecycle while sealed:

* **Change PIN** (PIN Settings; previous PIN was proven by the
  session unlock): the setup wizard runs sealed-aware -- the
  NVS-encryption consent is skipped (provisioning would erase the
  live sealed-session partition), the save updates the in-bundle
  verifier, then the salt rotates, the key is re-derived under the
  new PIN and the bundle resealed (`kern_sealed_change_pin`).  The
  split position chosen in the wizard persists in the header.
* **Forgot-PIN reset** (unlock page `Reset sealed store` button, or
  dev shell `resetstore`): deletes the sealed files without the
  PIN; the next boot is plaintext mode with no PIN configured
  (fresh setup).  Card secrets are unaffected (card PIN, tier 0).
  This is voluntary and holder-explicit (danger confirm); the
  automatic 10-attempt path instead also arms the BCB partition
  wipe.
* **Enrollment PIN rules**: `sealstore` accepts only 6-16 character
  PINs, matching the kern PIN rules (the touchscreen PIN prompt is
  a full keyboard -- letters, digits and symbols all allowed; a
  PIN longer than 16 could never be entered there).

### SeedKeeper pairing (multi-card)

Pairing binds this device to specific SeedKeeper cards so a swapped
or fake card cannot silently take over backup/restore.  It is a
*list* of records, not a single card -- one device may serve
several cards/wallets.

* One record per card in `<nvs>/seedkeeper_cards` (inside the sealed
  bundle when sealed; max 8 lines
  `"<authfp_hex|-> <pairfp_hex|->"`): the authentikey fingerprint
  `SHA256(authentikey)` and the pairing-secret fingerprint
  `SHA256(secret)`.
* The pairing secret is card-resident and vendor-independent
  (unlike the Satochip authentikey): label `kern-pairing`,
  `TYPE_DATA`, 32 bytes, created on the card with INS A3 mixing in
  device entropy, exported only on a PIN-verified secure-channel
  session (`seedkeeper_pairing_secret()`).
* Login with records present tries each record's authentikey
  fingerprint first: on mismatch the library returns
  `SEEDKEEPER_ERR_AUTHFP` *before* the card PIN is sent, so the page
  layer can retry the next record without burning card PIN tries;
  the pairing-secret fingerprint must then match the matched
  record.  With no records, the first PIN-verified card enrolls
  (TOFU) and creates its pairing secret.
* Additional cards enroll only via the hub **Pair Card** ceremony:
  an enroll-mode login stashes the fingerprints, a confirm dialog
  shows truncated fingerprints, and only on confirm is the record
  appended -- a card can never enroll itself during a
  backup/restore login.
* Runtime optionality: the hub **Pairing Required** toggle
  (`sk_pair_req`, default on) turns enforcement off without deleting
  records -- login is then legacy (card PIN + secure channel only,
  nothing pinned and nothing read/written on the card); turning it
  back on resumes checking the kept records.  **Remove Pairings**
  deletes all records with no card present (records file truncated,
  legacy fp files deleted so they cannot resurrect on load).  With
  enforcement on and no records, the next login re-enrolls
  TOFU-style.
* Legacy single-card files (`seedkeeper_authfp`/`seedkeeper_pairfp`
  in `<nvs>/` or `/data/kern/`) migrate into the first record on
  load.
* Downgrade latch: once a secure-channel card has been used, the
  `sc_required` setting refuses plaintext-mode cards for PIN/secret
  operations.

## 12. Where the live state is

This document is the design.  What is done, what is still open, the
session-start rules and the ordered next tasks live in
[status.md](status.md); bring-up history, safe points and the dated
reviews/assessments are in [archive/](archive/).
