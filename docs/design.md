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
  components/           target components: nexus5 platform, camera,
                        init-stub (boot/ramdisk), linux (kernel
                        configs/builder)
  scripts/              build, image and deploy wrappers + host helpers
  ../linux/             shared kernel tree (sibling of this repo):
                        7.3 (qcom-msm8974-7.3.y-wipe, default),
                        6.16 (qcom-msm8974-6.16.y-wipe) and
                        3.4 (airgap-cam-wipe) — no linux/ submodule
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
builder, boot-image packer), not a kern component; the camera RE archive
now lives (ignored) under `artifacts/camera-re-archive/` and is never
part of the build.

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
`components/nexus5/app_video_camera.c` reads Y8 frames from its socket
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
`/tmp/kern/camd.sock` (one Y8 copy per frame), controls on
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
calls to a backend — BCM2079x/NCI is the shipped backend (Nexus 5
only; the kernel driver is framed transport over `/dev/bcm2079x`
with `CONFIG_NFC` off, and `nfc_nci.c` is the NCI protocol layer on
top), PC/SC serves the simulator.  The component is fork-only:
upstream declined NFC integration (external-device policy), and
the never-implemented PN532 ESP stub backend was removed.
Upstream-adoption notes: [bitcoin.md](bitcoin.md#5-upstream-adoption-and-other-nfc-readers).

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

Three hammerhead kernels build from the shared `../linux` tree,
selected by `--kernel 3.4|6.16|7.3` (default **7.3**, the main
working kernel; branches `qcom-msm8974-7.3.y-wipe`,
`qcom-msm8974-6.16.y-wipe`, `airgap-cam-wipe` — see `status.md` §8
for the map).  The 3.4 CAF fork (same as `krux-nexus`, five topic
commits on `origin/lineage-23.2`) carries the camera/CPP fixes, the
kernel-only power-off wipe, USB gadget/adb fixes and the hammerhead
board fix (volume-key `master-en` plus panic restart;
`msm-pm8941.dtsi` stays upstream); it builds from a tracked minimal
config in `components/nexus5/kernel-configs/`, and its camera changes are
documented in [camera.md](camera.md).  The 6.16/7.3 kernels build from
their own tracked minimal configs with the V4L2 camera backend and an
equivalent `QCOM_RAM_WIPE` early-boot wipe.  All kernels are **GZIP** —
no XZ, no KernelSU, no kexec; use `zImage-dtb`.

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
(`mount(2)` syscalls; all bare kernel configs enable
`CONFIG_DEVTMPFS=y`), bridges `/dev/graphics/fb0`, handles the BCB /
Vol+ gate, and forks the firmware servant plus (dev builds) a serial
shell before any threads start.  PID 1 then forks kern as a child of a
minimal secret-free supervisor so kern's exit frees its memory under
`INIT_ON_FREE` before the supervisor requests the wipe reboot
(details in [kernel.md](kernel.md)).  Build/boot commands:
[build.md](build.md); current state: [status.md](status.md).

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
* **Shell**: dev builds carry the native serial CLI (UART
  `ttyHSL0`, plus USB ACM `ttyGS0` via the android gadget —
  host `/dev/ttyACM*`, `kern_bare.acm=0` opts out; both
  poll-multiplexed) and a busybox sub-shell (`sh` command);
  release builds (`KERN_BARE_SHELL=OFF`) have no shell at all and
  accept no serial input.  Debugfs follows the shell: mounted only in shell builds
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
  [research/hardening-kern-nexus5.md](archive/research/hardening-kern-nexus5.md).
* **LPASS/VENUS/QSEECOM (kernel config)**: the 3.4 bare configs disable
  `CONFIG_MSM_PIL_LPASS_QDSP6V5` (audio DSP) and `CONFIG_MSM_PIL_VENUS`
  (video-codec Hexagon) — bare kern has no client for either, and a
  forced-off dev kernel boots with camera + NFC working
  (tested 2026-12-14).  `CONFIG_QSEECOM` (Qualcomm TEE communicator,
  `/dev/qseecom`) is stripped in **release** bare builds only and
  retained (`=y`) in dev, so TEE experiments remain possible on the
  bench: enabling it only registers the misc char device; the driver
  talks to the TEE scheduler over SCM **only on ioctl from
  userspace**, kern-as-PID1 never opens it, and Qualcomm's fused
  secure-boot chain means arbitrary TZ apps will not load anyway.
  Residual concern in dev is attack surface (3.5k-line ioctl parser
  + SCM channel to the TEE), not activation; release removes it.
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
  latch) are the compensating controls; see
  [research/kern-nexus-security-audit.md](archive/research/kern-nexus-security-audit.md).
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

## 11. PIN, device verification and card identification

### PIN and storage (upstream model)

Master follows upstream kern: the PIN is verified with
PBKDF2-HMAC-SHA256 over a device salt derived via HMAC(KEY5)
(eFuse on ESP32-P4 hardware; a per-device file-backed simulator
secret on the Nexus 5 — weaker, see the trust limits in §10).
Failures are pre-incremented and committed before the slow KDF,
with exponential delay and a configurable wipe threshold
(default 10).  Anti-phishing words are derived only from the PIN
prefix and KEY5 — stable across firmware updates — and are
skipped when no eFuse secret is available.

NVS storage encryption (KEY4) requires consent at PIN setup:
provisioning erases and re-creates the NVS partition encrypted;
declining cancels PIN setup.  On the Nexus 5 the "encrypted"
simulator mode does not actually encrypt the serialized files,
so the PIN is a gate over plaintext local state, not
hardware-backed encryption.  Wallet secrets live on SeedKeeper
cards (tier 0) and never in local storage.

A sealed-store design (Argon2d PIN-derived AES-GCM bundle with
image-bound identity) and enforceable card pairing were built,
reviewed, and parked on `feature/sealed-vault-pairing-20261208`
(outer + kern) on 2026-12-08: without a hardware root of trust
the image binding authenticated nothing, the words changed on
every firmware update, and pairing required a card write (the
`kern-pairing` secret) plus export of a reusable secret into
device RAM.  The parked branch is the reference if a simpler
PBE envelope is ever wanted.

**Audit note — at-rest secrets on the Nexus 5 are not guaranteed.**
There is no hardware root of trust and no real eFuse on this port,
and audits/user documents must not claim forensic-copy resistance
for the PIN or for stored backups:

* **PIN.** The verifier is PBKDF2-HMAC-SHA256 over a salt derived via
  HMAC(KEY5), but KEY5 is emulated as a plain file
  (`efuse_hmac.key`) in the same `/data/kern/nvs/` directory as
  `pin_hash`. Anyone able to copy `/data` (recovery, unlocked
  bootloader, chip-off) therefore has salt + verifier and can
  brute-force the PIN offline (the PIN space is small; PBKDF2 only
  slows this linearly). The fail counter, delays and wipe threshold
  live in the same files, so copying/resetting state bypasses them.
  The PIN is an interactive access gate, not at-rest confidentiality.
* **Settings/local state.** Plain serialized files on the cache
  partition. The simulator "encrypted" NVS mode does not encrypt the
  files, and enrollment is skipped entirely off-ESP.
* **Stored backups.** KEF envelopes under `/data/kern/flash/` are
  AES-256 with PBKDF2-HMAC-SHA256 from the user-chosen backup
  password — security is exactly password entropy × iterations
  against offline attack on a copied envelope, with no device
  binding. A short or numeric backup password is trivially broken.
* **Anti-phishing words** are device-bound only against attackers
  without a state copy (the KEY5 file is inside the copy).
* What does hold: an attacker who must interact through the UI
  faces the delays/counters, and wallet secrets resident on
  SeedKeeper cards (tier 0) are protected by the card secure
  channel, never by local storage.

### Analyze Device

About → **Analyze Device** measures the
flashed state on a worker task.  Partitions are located by name
via the on-device GPT (the `aboot` partition is a raw LK segment
image — the `BOOTLDR!` container magic exists only in the factory
`bootloader-*.img` file, so content probing cannot find it).
Shown, per item, as `Name: word word` (white name, green words)
with a short hex id and the full SHA-256 below:

* the whole-device **fingerprint** — one stable value over the *stored*
  state only: aboot, boot and recovery logical hashes, the kern-file
  state hash (excluding the per-boot `urandom.seed`) and the lock flag;
* raw `aboot` (whole GPT-located partition) and primary GPT hashes,
  with the bootloader lock line under aboot;
* **logical** Android boot-image hashes for `boot` and `recovery`:
  SHA-256(header page ‖ kernel bytes ‖ ramdisk bytes), excluding page
  padding and partition tail — deliberately not the `.img` file hash;
  both rows are labelled `(logical, not .img)`;
* a `/data/kern/{nvs,flash}` kern-files hash (stable across journal
  noise);
* **Boot reason** parsed from `/proc/cmdline` (`androidboot.bootreason=`
  or `bootreason=`), **BCB request** snapshotted from the pre-clear
  `misc` BCB at `/tmp/kern/bcb.bin` (command field plus
  `--wipe_data`/`--wipe_cache` tokens; `none` if empty), and a
  **Boot hint** heuristic combining both (`fastboot`, `recovery`,
  `boot`, `unknown`);
* the devinfo lock flag (informational only — the byte is writable by
  root code).

Raw `cache` and `misc` hashes were removed: `cache` includes ext4
journal/free-space changes on every mount (259 MiB sweep, no stable
value) and its user state is already covered by the kern-files hash;
`misc` (BCB) is replaced by the parsed boot reason.

`bare_init` saves the first 2048 bytes of `misc` before clearing the
BCB so Analyze Device can report the request even though the block is
zeroed before UI starts.  The BCB path has no explicit booted-partition
field; the request + cmdline bootreason are used only as a heuristic.

The image build prints the matching host-side values via
`scripts/image-fingerprint.py` (called by `make-boot-image.sh`): file
SHA-256, layout, logical SHA-256 + 4 words.  Compare the build's
**logical words** with Analyze Device's **Recovery (logical, not
.img)** (or **Boot (logical, not .img)**) after flashing.  The same
script also fingerprints the ROM's Android `boot.img`, so the boot
partition can be checked against a known image (added security); the
trusted check remains the RAM-booted dev image.  `file sha256` is only the `.img`
file digest and does not appear on the device; raw partition rows
(aboot/GPT) are not image file digests.  A raw
whole-recovery-partition digest is not derivable from the `.img` either:
fastboot writes the image length and leaves the partition tail
unchanged, so only the logical digest is deterministic.  The earlier
`/kern_manifest` component-hash file and the running-source rows were
dropped: the logical hash is computed at build time and is the image
identity users compare.  6.16/7.3 bare images omit the CPP firmware
(raw CAMSS camera path via the single `camd` daemon; 3.4 keeps it).

**Runtime match proves nothing.**  On an unlocked bootloader the
flashed firmware can display anything, including your noted
words — a match on the installed image is diagnostic only.  The
trusted procedure is a **RAM-booted analysis**: `fastboot boot`
the bare-dev image from your own computer (nothing is flashed;
the chain up to `aboot` is LG-signed), open Analyze Device
State there, and compare the fingerprint against your notebook
note *before* entering a PIN anywhere.  Mismatch anywhere:
do not enter a PIN.

**Pre-power-off fingerprint.**  Every explicit power-off (the
power buttons on home/login/PIN-unlock) raises the usual
confirmation dialog with four fingerprint words added to its
text (`Device Fingerprint: word word word word` — independent
11-bit slices, ~44 bits, words in green), filled in
asynchronously by a worker measuring the stable inputs.  The
dialog is created with a same-shaped placeholder so the box and
buttons never move.  Tapping **Yes** powers off immediately at
any point — measurement never blocks emergency shutdown; **No**
cancels.  The user notes the words; the next trusted comparison
is the RAM-booted Analyze run above.  The automatic
session-expiry power-off is unchanged.

**Physical power button.**  A single press toggles the plain
screensaver (blank/wake; engage is delayed 400 ms so a deliberate
double-press can be distinguished, and a touch cancels the pending
engage).  A double-press within that window locks the device from
any screen (`session_lock_now` → lock face with the wallet
unloaded) — most pages have a Back button rather than the power
menu, so this is the emergency lock path.  The power-off dialog
itself carries a **Lock** button beside No/Yes (same lock+unload,
noted in the dialog text: “Locking unloads the wallet”), reachable
from the UI power buttons on home/login/PIN-unlock.  Wake from
screensaver is immediate.

**Residual risks (accepted).**  The wipe marker armed at boot
(kernel.md §3.2) cannot cover an attacker who holds Vol-Down and
`fastboot boot`s a RAM dumper before any kern code runs — an
inherent limit of the unlocked bootloader.  Device and card are
both swappable by anyone with unsupervised access: tamper
evidence ultimately rests with the user.  Either accept that
responsibility, or store device and card in separate
tamper-evident bags (and check both seals before use).

### SeedKeeper cards: trusted, identified on demand

Cards are trusted — there is no pairing enforcement and nothing
is written to the card for identification.  A malicious or swapped
card is the user's responsibility (see the tamper-bag note above):
identification exists so the user notices a swap, not to defeat a
hostile card — a backdoored card can ignore device entropy mixed
on-card (new-seed flow) and can lie about its identity within the
protocol.

Operations are PIN-first, single-presentation: type the PIN, tap
the card once, and login + operation run in that one hold (select
applet, read status, refuse plaintext-mode cards, establish the
secure channel, pin the fingerprint recovered in that same
presentation, then VERIFY_PIN).  Identification used to run before
the PIN as its own presentation; on-device measurement (Dec 8)
showed that doubling the RF handshakes per operation — with a
mandatory card release for the touchscreen in between — compounded
the B2 timeout failures, while the PIN-first shape worked.  The
check is therefore opt-in:

- **Identify Card** (SeedKeeper menu): tap the card read-only
  (select, status, secure-channel init), show two BIP39 words
  (22 bits of `SHA256(fingerprint)`) plus a truncated hex id,
  flagged **NEW CARD** on first contact this runtime (volatile
  RAM seen-set, cleared on reboot; nothing is persisted), and
  return.  No PIN is involved.
- Every PIN screen recommends running Identify Card first until
  some card was identified this runtime.  A user who skips it
  sends the PIN to the tapped card; plaintext cards are still
  refused and operations stay bound to the presented card.

Deferred flows (backup) collect PIN, label and passphrase first;
the write's login identifies and verifies in its one presentation.

## 12. Where the live state is

This document is the design.  What is done, what is still open, the
session-start rules and the ordered next tasks live in
[status.md](status.md); bring-up history, safe points and the dated
reviews/assessments are in [archive/](archive/).
