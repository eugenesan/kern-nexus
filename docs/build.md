# Build and deploy

This is the concrete build guide for `kern-nexus`.  It assumes the
repository is checked out at `~/Develop/src/kern-nexus` and the reference
port at `~/Develop/src/krux-nexus`.

## Quick start

Build everything from scratch (dependencies, kern, camd, host tests,
bare dev+release images, simulator) and publish the finished artifacts
to `artifacts/`:

```sh
sudo apt install build-essential cmake libsdl2-dev libmbedtls-dev zlib1g-dev \
  gcc-arm-linux-gnueabihf cpio xz-utils bc flex bison   # see §1 for the full list
bash scripts/build-all.sh
# -> artifacts/kern-nexus-bare-dev.img       (7.3 default kernel, shell; fastboot boot only)
# -> artifacts/kern-nexus-bare-release.img   (7.3 wipe kernel, sealed; flash to recovery)
# -> artifacts/kern_simulator                (host simulator, PC/SC backend ON)

bash scripts/run-simulator.sh                # simulator, default 540x960
fastboot boot artifacts/kern-nexus-bare-dev.img   # RAM-boot the dev image (never flash boot)
```

The deprecated recovery (TWRP-context) dev image is opt-in:
`bash scripts/build-all.sh --recovery` or
`bash scripts/build-image-recovery.sh --dev`.  Individual pieces are in
§2–§4 below; simulator-only builds are in §3 ("Simulator (host)").

## 0. Build locations

Generated build output is localized below a caller-selected target
root (`$KERN_NEXUS_TMP`, default `${TMPDIR:-/tmp}/kern-nexus`), in
exactly three generated roots:

| path | what |
|---|---|
| `$KERN_NEXUS_TMP/artifacts/build` (`$KERN_NEXUS_BUILD`) | kernel `O=` (`ko/`), CMake trees, binaries, unpublished images, boot-image scratch |
| `$KERN_NEXUS_TMP/artifacts/deps` (`$KERN_NEXUS_DEPS`) | static mbedTLS and zlib installs |
| `$KERN_NEXUS_TMP/artifacts/tests` (`$KERN_NEXUS_TESTS`) | host-test objects/binaries, cUR work, k_quirc build, simulator runtime data and screen grabs |

`$KERN_NEXUS_BUILD`, `$KERN_NEXUS_DEPS` and `$KERN_NEXUS_TESTS` may be
overridden individually; when they are, those paths become the
generated roots.  Other entries below the target's `artifacts/`
directory—downloads, devtools, published images, the TWRP template,
README, and any user files—are sibling artifacts, not build output.

Publishing is the one deliberate copy out of the generated roots:
verified final images are copied to the repository checkout at
`artifacts/kern-nexus-bare-{dev,release}.img` (each publish overwrites
the previous image; `kern-nexus-recovery-dev.img` likewise when
built), and the simulator binary to `artifacts/kern_simulator`—see §4
and `artifacts/README.md`.  The repository's `artifacts/` holds the
TWRP template, its README, and the gitignored published
images/simulator.  The default target is on tmpfs, so a reboot clears
generated output; re-run the dependency scripts after that.

Every packed boot image prints an **image fingerprint** block from
`scripts/image-fingerprint.py` (called by `scripts/make-boot-image.sh`):
the `.img` file SHA-256, image layout, the **logical SHA-256** and its
4 BIP39 words (`device_verify_words4()` — two independent 24-bit
slices, ~44 bits).  Compare:

* `file sha256` = `sha256sum` of the published `.img` file;
* `logical sha256`/`logical words` = SHA-256(header page ‖ kernel bytes
  ‖ ramdisk bytes), excluding page padding and the partition tail.  Once
  the image is flashed this is the **Recovery (logical, not .img)** or
  **Boot (logical, not .img)** row in Analyze Device — it is
  deliberately *not* the `.img` file SHA-256.

The script also accepts the ROM's Android `boot.img`: run
`python3 scripts/image-fingerprint.py <android-boot.img>` and compare
its **logical words** against Analyze Device's `Boot (logical, not
.img)`.  Fingerprinting the Android boot image adds security by
checking the boot partition contents against a known ROM image; as with
all runtime measurements, the trusted check is still made from the
RAM-booted dev image rather than trusting a potentially modified
installed kernel.

No `/kern_manifest` is packaged: component hashes and the running-source
parse/match were removed; Analyze Device shows only the whole-device
fingerprint, the partition/logical hashes, the kern-files hash, the
boot reason parsed from `/proc/cmdline`, the pre-clear BCB request
snapshotted to `/tmp/kern/bcb.bin`, and a boot hint derived from both.
6.16/7.3 bare images also omit the CPP firmware (raw CAMSS camera path
via the single `camd` daemon; 3.4 keeps the firmware file in the ramdisk
for its CPP camera path).

Raw partition rows in Analyze Device such as Bootloader (aboot) and GPT
are partition/block digests, not image-file digests.  Raw cache/misc
hashing was removed: cache changes on every ext4 mount and its state is
covered by the kern-files hash; misc (BCB) is replaced by boot reason.
The raw **whole-recovery-partition** digest is
also not predictable from the `.img` alone: LK `fastboot flash recovery`
writes only the image bytes and leaves the rest of the 0x1600000-byte
partition untouched, so the tail depends on what was flashed before.
Measured on hammerhead: raw recovery `2538a5e2...` differed from
image+zero-tail (`7c7bbf57...`) and image+prior-backup-tail
(`bd46ce7b...`); the bytes after the image still held a previous dev
image.  Only a full-partition zero-padded image/flash would give a
deterministic raw hash; Analyze Device intentionally uses the logical
hash (which the build now prints) instead.

For a project-local target outside system `/tmp`:

```sh
export KERN_NEXUS_TMP="$PWD/.kn-build"   # gitignored; see .gitignore
bash scripts/build-all.sh --clean
```

`--clean` removes and recreates only
`<target>/artifacts/{build,deps,tests}`.  `kern_clean_target` in
`scripts/env.sh` additionally refuses any individual target outside
those three roots.  Downloads, devtools, published images, the TWRP
template and every other sibling below `<target>/artifacts/` are
preserved, wherever the target root points.

**Disk space.** Measured on this machine (2026-12-14): a bare-dev
build tree is ~1 GB (kernel `O=` dir ~660 MB); a full `build-all`
tree (dev+release kernels sequentially in the shared `ko-bare`,
simulator, tests, all variants) is ~2.5 GB.  Budget **≥3 GB** for
the build root, plus ccache if enabled (~1–5 GB, default max 5 GB
in `~/.cache/ccache`; the kernel/kern builds use it via
PATH-prefixed compiler names).  The default root is tmpfs: count it
against RAM as well as disk.

## 1. Toolchain

| tool | version/use |
|---|---|
| `arm-linux-gnueabihf-gcc` | host cross compiler, 15.2.0 on this machine; ARMv7 hard-float |
| `arm-linux-gnueabihf-strip`, `ar`, `ranlib` | binutils |
| `cmake` ≥ 3.16 (4.2 here) | kern build |
| `make`, `bc`, `flex`, `bison`, `python3`, `cpio`, `gzip`, `xz`, `git` | kernel and image builds |
| `adb`, `fastboot` | deploy/diagnose |
| `dtc` | optional DTB inspection |
| `libz` (ARM static) | libwally/BBQr/deflate; vendored at `kern/third_party/zlib`, built by `scripts/build-zlib.sh` |
| **mbedTLS 3.x** (ARM static) | kern `crypto_utils`, PIN, KEF, SeedKeeper SC |
| **LVGL 9.5** | vendored tree, no `FetchContent` on an offline build |
| `libwally-core` | `kern/components/libwally-core/upstream` submodule |

The target is **not** built with ESP-IDF.  ESP-IDF remains only in `kern/`
as the upstream build; the nexus5 CMake project uses the host cross
compiler and the platform shims.

The host sysroot is `/usr/arm-linux-gnueabihf`.  Static `libc.a` and
`libpthread.a` are there; mbedTLS and zlib must be built for the same
sysroot.  Do not link the host's x86 libraries.

`components/nexus5/toolchain-armhf.cmake` sets:

```
-march=armv7-a -mtune=cortex-a15 -mfpu=neon-vfpv4 -mfloat-abi=hard
-O2 -D_DEFAULT_SOURCE -static -pthread
-Wl,--gc-sections
```

`libwally-core` must be compiled with `HAVE_GETRANDOM` **off** (Linux 3.4
has no `getrandom(2)`) and `WALLY_ABI_NO_ELEMENTS`.

### mbedTLS — why the target needs it

kern uses mbedTLS directly on the ESP32-P4: `main/core/crypto_utils.c`,
`pin.c`, `kef.c` and the simulator's `efuse_hmac_sim.c` call mbedTLS for
AES, HMAC, PBKDF2 and PSA.  On ESP-IDF those libraries are supplied by the
IDF build; on Linux there is no IDF, so a static ARM mbedTLS is a real
dependency, not an optional one.  `scripts/build-mbedtls.sh` builds a
pinned source tree at `kern/third_party/mbedtls` (submodule, v3.6.7) into
`/tmp/kern-nexus/artifacts/deps/mbedtls-armhf` (static).  `scripts/build-zlib.sh` does the
same for `kern/third_party/zlib` (v1.3.1) into `/tmp/kern-nexus/artifacts/deps/zlib-armhf`.  `MBEDTLS_SRC` can override the
source path; the script does not download.  Required modules: `mbedtls`, `mbedcrypto`, `mbedx509`, PSA
crypto headers.

If the goal is to avoid mbedTLS entirely, the alternative is to port
`crypto_utils`/PIN/KEF to libwally-core's primitives and a small AES
implementation.  That is more work and more code to audit; the recommended
path is a pinned mbedTLS.

### LVGL — why it is not already there

`kern`'s ESP-IDF build pulls LVGL through
`main/idf_component.yml` (`lvgl/lvgl 9.5.*`) into `managed_components/` at
IDF configure time.  That directory is generated, not part of the repo.
The simulator CMake uses `managed_components/lvgl__lvgl` if it exists and
otherwise fetches LVGL from the network.  For the target, LVGL is now a
pinned submodule at `kern/third_party/lvgl` (tag `v9.5.0`); `components/nexus5/
CMakeLists.txt` requires that path and fails rather than fetching.

`components/nexus5/lv_conf.h` enables `LV_USE_LINUX_FBDEV` and
`LV_USE_EVDEV`, 32-bit color and the fonts kern uses.

## 2. Kernel

All kernels build from the one shared kernel tree at `../linux`
(override with `KERNEL_TREE`), checked out on the branch for the
selected kernel.  The build scripts validate that (`scripts/kernel-common.sh`):
the tree's `HEAD` must be the tip of the kernel's branch and carry no
tracked modifications, so switch it explicitly when changing kernels:

| kernel | branch in `../linux` | builder | config |
|---|---|---|---|
| **7.3** (default, main working kernel) | `qcom-msm8974-7.3.y-wipe` | `scripts/build-kernel-modern.sh` | `components/linux/configs/7.3.config` |
| 6.16 | `qcom-msm8974-6.16.y-wipe` | `scripts/build-kernel-modern.sh` | `components/linux/configs/6.16.config` |
| 3.4 | `airgap-cam-wipe` (on `origin/lineage-23.2`: camera/CPP, wipe, USB, board) | `scripts/build-kernel.sh` | `components/linux/configs/3.4[-dev|-recovery-dev].config` |

There is no in-tree `linux/` submodule any more.  Select the kernel
with `--kernel 3.4|6.16|7.3` (branch names work too) or `KERN_KERNEL`;
the default is **7.3**.  Each variant's config file is a minimal
`savedefconfig` (the diff from Kconfig defaults); builders copy it to
`$OUT/.config`, run `olddefconfig` and build, with no profile/check
layer.  Refresh one with `build-kernel-modern.sh save-config` (or
`make savedefconfig`).  6.16/7.3 builds use `KERN_CAM_V4L2=ON` (the
V4L2/media-controller `camd_v4l2.c` transport) and a ttyMSM0 +
earlycon boot cmdline.  Both dev and release variants carry the
early-boot wipe on 6.16/7.3 (dev is still only ever `fastboot boot`ed;
note the dev kernel arms the `/sys/kernel/wipe/arm` marker at kern
start, so a normal reboot/poweroff without an explicit `wipe=test`
will make the next wipe-capable boot wipe and power off).  7.3
publishes the canonical `artifacts/kern-nexus-bare-{dev,release}.img`;
6.16 and 3.4 publish
`artifacts/kern-nexus-bare-{6.16,3.4}-{dev,release}.img` so they never
clobber the 7.3 release image.  6.16/7.3 `--release` is the
recovery-installed wipe image (no shell/busybox shell, gate enabled);
its full recovery-flashed wipe cycle has been verified on-device.  See
`components/nexus5/README.md` (kernel configs) and `kernel.md`.

```sh
# 7.3 (default): dev + release bare images
bash scripts/build-image-bare.sh --dev
bash scripts/build-image-bare.sh --release

# 6.16 / 3.4 bare dev/release images
bash scripts/build-image-bare.sh --dev --kernel 6.16
bash scripts/build-image-bare.sh --release --kernel 6.16
bash scripts/build-image-bare.sh --dev --kernel 3.4
bash scripts/build-image-bare.sh --release --kernel 3.4
```

Non-default kernels suffix their build outputs (`ko-bare-6.16/`,
`nexus5-bare-6.16/`, `kern-nexus-bare-6.16`,
`boot-kern-bare-6.16-{dev,release}.img`, likewise `-3.4`) under
`$KERN_NEXUS_BUILD`; 7.3 keeps the unsuffixed `ko-bare/`,
`nexus5-bare/`, `kern-nexus-bare`, `boot-kern-bare-{dev,release}.img`.
`scripts/build-all.sh --kernel <kind>` (default 7.3) builds both
images for that kernel plus deps, host tests and simulator.

```sh
bash scripts/build-kernel.sh            # 3.4, wipe-enabled (release default)
# -> $KERN_NEXUS_BUILD/ko/arch/arm/boot/zImage-dtb
#    (default: /tmp/kern-nexus/artifacts/build/ko/...)

# Development: no RAM wipe on poweroff (no second boot / power-off).
bash scripts/build-kernel.sh --no-wipe
# from-scratch kernel build: add --clean (wipes only the ko dir)

bash scripts/build-kernel-modern.sh                 # 7.3 (default) -> $KERN_NEXUS_BUILD/ko-7.3/...
bash scripts/build-kernel-modern.sh --kernel 6.16   # -> $KERN_NEXUS_BUILD/ko-6.16/...
```

> **Heavy development (3.4): build with WIPE disabled.**  With the wipe
> enabled (the release default), a power-off request enters the
> wipe-reboot path and the phone ends up powered off — painful during
> reboot-heavy test loops.  For day-to-day 3.4 development use the
> `--no-wipe` kernel above (`KERN_WIPE=0 bash scripts/build-kernel.sh`);
> 3.4 bare-dev images are no-wipe by construction.  The switch is
> kernel-side (`3.4-dev.config` omits `CONFIG_MEMORY_WIPE*`); kern
> itself has no wipe toggle.  Publish/ship only wipe-enabled images.
> The 6.16/7.3 kernels carry the wipe in both dev and release configs —
> their dev images are `fastboot boot` test images only, never flashed.

The 3.4 script:

1. requires the shared `../linux` tree on branch `airgap-cam-wipe`;
2. copies the selected minimal config (`configs/3.4.config` for
   `--wipe`/default, `configs/3.4-dev.config` for `--no-wipe`, or
   `KERNEL_CONFIG=...` for the recovery-dev variant);
3. runs `olddefconfig` and builds `zImage-dtb` with the host cross
   compiler.

**Use `zImage-dtb`**, not `zImage`.  A plain `zImage` has no appended DTB
and the bootloader refuses it.

The kernel features the port depends on:

* `CONFIG_KERNEL_GZIP=y` — gzip kernel (the bootloader cannot take XZ);
* `CONFIG_KEXEC` off — the wipe is entered from the bootloader path;
* `CONFIG_MEMORY_WIPE=y`, `CONFIG_MEMORY_WIPE_ON_POWEROFF=y`;
* `CONFIG_NFC_BCM2079X=y`;
* camera/CPP/ISP options in the tracked 3.4 config;
* `CONFIG_DEVTMPFS=y` for bare 3.4 configs (TWRP's ueventd is only used
  by the deprecated recovery-dev variant, which uses its own config).

`components/nexus5/README.md` documents the kernel config files and the
air-gap configuration guideline; `kernel.md` covers the wipe design,
memory accounting and init-on-free/supervisor behaviour.

## 3. kern (the C binary)

```sh
bash scripts/build-kern.sh
# -> $KERN_NEXUS_BUILD/kern-nexus
```

The script configures `components/nexus5` with
`-DCMAKE_TOOLCHAIN_FILE=components/nexus5/toolchain-armhf.cmake`, builds
`kern-nexus`, and fails if the result is not a static ARM ELF.  It does
**not** build the ESP32 boards.

The CMake target compiles:

* `kern/main/**` (core, pages, QR, UI) — excluding the ESP `video`
  component and hardware-specific BSPs;
* `kern/components/{libwally-core,cUR,k_quirc,bbqr,deflate_codec,bip138,secure_memory}`;
* `components/nexus5/**` — fbdev/evdev/BSP/power/FreeRTOS/NVS shims;
* `components/camera/**`;
* `kern/components/{seedkeeper,nfc}/**` (internal since the Dec 10 rebase);
* LVGL 9.5 with fbdev/evdev.

It links `mbedtls`, `mbedcrypto`, `mbedx509`, `z`, `pthread`, `m`.

`scripts/build-camd.sh` builds the camera daemon as `camd` for both
kernel families: `camd.c` is the daemon and 6.16/7.3 builds compile
the V4L2 transport `camd_v4l2.c` into the same binary (no separate
binary/name; select with `KERN_CAM_V4L2=1`/`CAMD_V4L2=1`).
`build-image-recovery.sh` bundles it as `/opt/kern/camd` next to kern
and the CPP firmware.  `build-all.sh` runs mbedTLS, zlib, kern, camd,
the host tests, the bare dev+release images and the simulator in
order (`--recovery` adds the deprecated 3.4 recovery dev image),
which is the way to prove the tree still builds from scratch.

### Bare variant (shipping form)

`scripts/build-image-bare.sh` builds kern as PID 1 (`/init`) in a
minimal initramfs on the experiment kernel — no TWRP, no userspace;
PID 1 mounts proc/sysfs/devtmpfs itself (see `design.md` §10).  This is
the delivered signer form; the recovery variant above is dev-only and
deprecated.

```sh
bash scripts/build-image-bare.sh --dev        # shell+busybox, 7.3 kernel (default)
bash scripts/build-image-bare.sh --release    # no shell, 7.3 wipe kernel
# -> artifacts/kern-nexus-bare-{dev,release}.img (published; 7.3)
```

Dev is for `fastboot boot` testing only (never flash it anywhere);
release is the image flashed to `recovery`.  The bare build differs
from the recovery build above in four ways: `KERN_BARE_INIT=1`
(kern as PID 1), camd compiled **in-process** (`KERN_CAMERA_IN_PROCESS=ON`
— no external `camd` binary in the ramdisk), `KERN_BARE_SHELL` (dev
on, release off), and `KERN_BARE_WIPE` (3.4: dev off, release on;
6.16/7.3: wipe in both variants; the script builds/verifies the
matching `ko-bare` kernel config either way).  Dev autostarts by
default (skips the Vol+ gate;
`--no-autostart` or `KERN_BARE_AUTOSTART=0` re-enables it).  Knobs:
`--no-busybox`, `--no-publish`, env `KERN_BARE_PERSIST=cache|userdata|ramfs`,
`KERN_BARE_GATE_MS=<n>`, `KERN_CAM_VERBOSE=1`, `SKIP_KERNEL=1` /
`SKIP_KERN=1`.  Full knob details live in the script header.

Host tests (no device): `bash scripts/test.sh` (sighash vectors, the
SeedKeeper library and applet-emulator flows, cUR, QR/k_quirc and kern's
core/QR suites).  Everything is built under `$KERN_NEXUS_BUILD`: cUR's
suite from a copy (`scripts/build-cur-tests.sh`), and kern's QR test
builds cUR's archive there through `UR_BUILD`, which `scripts/test.sh`
exports.  The `bip138` and core PSBT suites need host mbedTLS
(`libmbedtls-dev`: `psa/crypto.h`, `-lmbedcrypto`) and are skipped with a
clear message when it is absent.

```sh
bash scripts/build-cur-tests.sh                      # cUR alone (copy in /tmp)
UR_BUILD=/tmp/x bash -c 'cd kern && make -C main/qr/test run'   # explicit
```

Expected output: ELF 32-bit ARM, statically linked, no `NEEDED` entries.
Check with:

```sh
file "$KERN_NEXUS_BUILD/kern-nexus"
arm-linux-gnueabihf-readelf -d "$KERN_NEXUS_BUILD/kern-nexus" | grep NEEDED
```

### In-process camd (experimental, default OFF)

With `-DKERN_CAMERA_IN_PROCESS=ON`, `camd.c` is linked into the kern
binary (as `camd_main`, with `KRUX_RELEASE=1`) and launched as a
`fork()`+`execv("/proc/self/exe", "--camd")` child; the external daemon
remains the shipped default.  Build it in a separate tree so the shipped
binary is untouched:

```sh
cmake -S components/nexus5 -B "$KERN_NEXUS_BUILD/nexus5-inproc" \
  -DCMAKE_TOOLCHAIN_FILE=$PWD/components/nexus5/toolchain-armhf.cmake \
  -DCMAKE_BUILD_TYPE=Release \
  -DMBEDTLS_ROOT="$KERN_NEXUS_DEPS/mbedtls-armhf" \
  -DZLIB_ROOT="$KERN_NEXUS_DEPS/zlib-armhf" \
  -DKERN_CAMERA_IN_PROCESS=ON
cmake --build "$KERN_NEXUS_BUILD/nexus5-inproc" -j8
```

`build-image-recovery.sh` then picks it up with `KERN_BIN="$KERN_NEXUS_BUILD/nexus5-inproc/kern-nexus"`
(dev images only; `fastboot boot`, never flash `boot`).

The in-process camera does not write to stdout (the recovery service
redirects it to `/dev/null`); its lifecycle log is a bounded ring.
Development dump paths:

```sh
# On-demand dump of all lifecycle lines (parent + exec'd children):
adb shell 'touch /data/kern/camera_log_dump; sleep 3; cat /data/local/tmp/kern-camera.log'
# Continuous append log (capped at 256 KiB):
adb shell 'cat /data/local/tmp/kern-camera-runtime.log'
```

The exec'd child also writes its private ring to
`/data/local/tmp/kern-camera-child.log` just before quiescing.  Do **not**
add `-Dprintf=kern_camera_log` for `camd.c`: GCC then treats
`kern_camera_log` as the `printf` builtin and optimizes the calls away —
lifecycle logging uses explicit `kern_camera_log()` calls.  Original
Stage 1 verification record: [archive/STAGE1-CAMERA-IN-PROCESS.md](archive/STAGE1-CAMERA-IN-PROCESS.md).

### Simulator (host)

The LVGL UI simulator (`kern/simulator/`) builds the real kern pages
for the host. The published binary lives at `artifacts/kern_simulator`
(gitignored, like the images); run it through the wrapper, which
defaults to a 540×960 window and a persistent data dir:

```sh
bash scripts/run-simulator.sh                 # 540x960, $KERN_NEXUS_TESTS/simulator-data
bash scripts/run-simulator.sh 320x480         # explicit size
bash scripts/run-simulator.sh --width 1024 --height 600 --data-dir /tmp/sim-x
```

System dependencies (Debian/Ubuntu):

```sh
sudo apt install build-essential cmake libsdl2-dev   # base build
sudo apt install libpcsclite-dev pcscd libccid       # only for the PC/SC NFC build
```

LVGL comes from in-tree sources only: `-DLVGL_DIR`, then
`managed_components/lvgl__lvgl` if present, then the pinned vendored
submodule `kern/third_party/lvgl` (v9.5.0, shared with the Nexus
build).  The simulator never fetches it.  mbedTLS likewise comes
from the local install in `$KERN_NEXUS_DEPS` (or a system
`libmbedtls-dev`); only the dependency tarball scripts populate
`artifacts/downloads/` on a cold cache.  Build and publish to
`artifacts/kern_simulator`
with the wrapper script (also run by `build-all.sh`):

```sh
bash scripts/build-simulator.sh            # PC/SC NFC backend ON (default)
bash scripts/build-simulator.sh --no-pcsc  # portable binary, no NFC backend
bash scripts/build-simulator.sh --no-publish
```

Equivalent manual build (both variants configure into
`$KERN_NEXUS_BUILD/simulator-build`):

```sh
source scripts/env.sh
cmake -S kern/simulator -B "$KERN_NEXUS_BUILD/simulator-build"            # no NFC
cmake -S kern/simulator -B "$KERN_NEXUS_BUILD/simulator-build" -DKERN_SIM_PCSC=ON  # with NFC
cmake --build "$KERN_NEXUS_BUILD/simulator-build" -j"$(nproc)"
cp "$KERN_NEXUS_BUILD/simulator-build/kern_simulator" artifacts/kern_simulator
```

Without NFC, SeedKeeper card operations fail cleanly as "NFC device
unavailable" and everything else is identical. With NFC (PC/SC host
backend, `components/nfc/nfc_pcsc.c`), any CCID reader +
ISO14443-4 card exercises the full pages/secure-channel flow
(Identify / PIN login / status) in the simulator.

Runtime requirements for the PC/SC build: `pcscd` running and able to
open the reader. The distro daemon runs as its own user, so the reader
needs a udev rule granting access (adjust VID:PID):

```sh
echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="2ce3", ATTR{idProduct}=="9567", MODE="0666"' \
  | sudo tee /etc/udev/rules.d/99-seedkeeper-reader.rules
sudo udevadm control --reload-rules && sudo udevadm trigger --action=change --subsystem-match=usb
# replug the reader if permissions do not update in place
```

Without sudo, a user-owned pcscd can run in a mount namespace (the
reader's ACL usually already grants your user rw):

```sh
unshare -rm bash -c 'mount -t tmpfs tmpfs /var/run/pcscd; \
  pcscd --foreground --disable-polkit & sleep 4; \
  DISPLAY=$DISPLAY SDL_VIDEODRIVER=x11 bash scripts/run-simulator.sh 320x480'
```

Multi-interface readers (e.g. contact + contactless interfaces of one
enclosure) are handled by trying every enumerated PC/SC reader in
turn. The ESP-IDF firmware build never defines the PC/SC backend.

## 4. Ramdisk and boot image

```sh
bash scripts/build-image-recovery.sh --dev       # dev (adb on), published
bash scripts/build-image-recovery.sh --devmode   # kern-by-default dev image (not published)
# (no --release: recovery is a dev-only platform; release = bare)
```

The variants use different kernels: `--release` uses the wipe-enabled
shipped kernel in `$KERN_NEXUS_BUILD/ko`, while `--dev`/`--devmode` use a
**no-wipe** kernel in `$KERN_NEXUS_BUILD/ko-dev` (reboot-heavy test loops
must not take the wipe power-off path). The image script builds the
variant kernel when it is missing or its wipe config does not match, and
verifies the config either way; `SKIP_KERNEL=1` skips the build.

The script builds the init stub (into `$KERN_NEXUS_BUILD`, not
`components/init-stub/`), packs the TWRP ramdisk, installs kern, camd and the CPP
firmware, and then makes the boot image:

```
$KERN_NEXUS_BUILD/ramdisk-kern-bundled     # standard images
$KERN_NEXUS_BUILD/boot-kern-recovery-dev.img  # --dev (recovery is dev-only)
```

**Publishing.**  Build outputs stay in `$KERN_NEXUS_BUILD`; the
standard-mode builds above also publish to `artifacts/` (previous file
overwritten, not archived; re-publishing an identical image is a no-op):

| published name | source build output |
|---|---|
| `artifacts/kern-nexus-recovery-dev.img` | `boot-kern-recovery-dev.img` (`--dev`) |

`build-all.sh` defaults to the bare images (dev+release) plus the
simulator; the recovery dev image builds only with `--recovery`
(recovery has no release variant; bare release is the signer image).
`--no-publish` skips the copy on the individual builders.  The bare
variants follow the same scheme via `scripts/build-image-bare.sh`
(`kern-nexus-bare-{dev,release}.img`).
`artifacts/` is gitignored (except its README and the TWRP template),
so these are local preserved copies, not tracked releases.  Scheme
details: `artifacts/README.md`.  (Note: `kern-nexus-recovery-dev.img` is the
standard-mode dev image above, not the separate `boot-kern-recovery-devmode.img`
devmode image.)

**Bare images** (`scripts/build-image-bare.sh`, no TWRP — see
`design.md` §10):

```sh
bash scripts/build-image-bare.sh --dev        # shell+busybox, 7.3 kernel (default)
bash scripts/build-image-bare.sh --release    # no shell, no busybox, 7.3 wipe kernel
# -> artifacts/kern-nexus-bare-{dev,release}.img (published; 7.3)
```

Dev is for `fastboot boot` testing; release is the one to flash to
`recovery`.  Knobs: `--autostart` (skip Vol+ gate, dev only),
`--no-busybox`, `--no-publish`; env `KERN_BARE_PERSIST=cache|userdata|ramfs`,
`KERN_BARE_GATE_MS=<n>`, `KERN_CAM_VERBOSE=1` (camd printf trace to
serial), `SKIP_KERNEL=1` / `SKIP_KERN=1`.  Busybox is built static from
source by `scripts/build-busybox.sh` (seeded android_defconfig,
batch resolved; no ccache wrapper — a PATH wrapper named as the cross
compiler sends ccache into recursive self-invocation).

**Dev CLI transports.**  The bare dev shell serves on UART
(`/dev/ttyHSL0`) and, by default, on USB ACM (`/dev/ttyGS0` via the
android gadget, host side `/dev/ttyACM*`) — poll-multiplexed, so
either works when the other is absent.  Opt out with the kernel
cmdline knob `kern_bare.acm=0`.  Release builds have no shell and
no ACM console.  From the dev shell, `reboot-bootloader` restarts
into fastboot (busybox `reboot` cannot pass a restart command:
without `-f` it signals PID 1, with `-f` it lands in Android).  Framebuffer screenshots over ACM:
`python3 scripts/screen-grab.py` (device-side `dd|gzip|base64`,
host-side PNG conversion; one PNG per fb page — run it while the
screen of interest is displayed).  Dev builds never power off on
session expiry (lock only), so idle devices stay reachable.
To compare a Verify Device State reading against
host-computed hashes, note that partitions are located via the
on-device GPT by name (design §11); the device fingerprint covers
stable inputs only (raw cache/misc excluded).

The template is
`artifacts/twrp-3.7.0_9-HH.R.17-MADV_WIPEONFORK.img`.  The header (load
addresses, page size, cmdline) is copied from it; do not invent those
numbers.  The maximum image size is 23,068,672 bytes.

The delivered image is **gzip** because it is written to a partition; XZ
is not used (the hammerhead bootloader cannot unpack it).

## 5. Deployment modes

| mode | image | what starts | adb | use |
|---|---|---|---|---|
| **standard dev** | `boot-kern-recovery-dev.img` (same with `--dev`) | TWRP; kern on request | on | on-device testing (dev only -- no sealed recovery variant) |
| **development** | `boot-kern-recovery-devmode.img` | kern by default; Vol+ TWRP | on | bench |

The sealed stub renames `/sbin/adbd` to `/sbin/adbd.off` in every path.
`start-adb` restores it; `start-serial` is the UART fallback.

## 6. Flash and boot

Development: boot without writing a partition:

```sh
adb reboot bootloader
fastboot boot "$KERN_NEXUS_BUILD/boot-kern-recovery-devmode.img"
```

Delivered signer firmware: write **recovery only** (bare release):

```sh
adb reboot bootloader
fastboot flash recovery "$KERN_NEXUS_BUILD/boot-kern-bare-release.img"
```

Then choose **Recovery mode** in the bootloader.  **Never flash `boot`.**
A plain power-on starts the boot partition (Android), not this image.

Sideload (also the way to repair a broken Android `/system`):

```sh
# In TWRP: Advanced -> ADB Sideload -> swipe
adb sideload lineage-*.zip
```

Sideload is reliable with adbd **off**.  If adbd is running, stop it
(`setprop ctl.stop adbd`) or reboot first.  TWRP's sideload child is
`execl("/sbin/recovery", "recovery", "--adbd", ...)`; the
`/sbin/recovery -> recovery.stock` symlink is mandatory.

## 7. Updating kern during development

The development image runs `/data/kern/kern-nexus` when present, else
`/opt/kern/kern-nexus`.  Deploy without repacking:

```sh
bash scripts/build-kern.sh
bash scripts/deploy.sh dev
# pushes to /data/kern/kern-nexus, stops/starts the kern service
```

`scripts/deploy.sh fastboot` uploads a boot image and `fastboot boot`s it.
`scripts/deploy.sh recovery` flashes a sealed image to recovery (explicit
confirmation required).

The manual loop used while working on the camera or SeedKeeper, when the
image on the device is already current:

```sh
adb push "$KERN_NEXUS_BUILD/kern-nexus" /opt/kern/kern-nexus
adb push "$KERN_NEXUS_BUILD/camd" /opt/kern/camd
adb shell 'chmod 755 /opt/kern/kern-nexus /opt/kern/camd;
           kill -9 $(pidof kern-nexus); kill -9 $(pidof camd);
           rm -f /data/kern/camd.sock /data/kern/camd-ctl.sock;
           /sbin/start-kern'
```

`kern-nexus` spawns `camd` at boot if it is not already running; killing
both and removing the sockets avoids reusing a stale daemon.  When
reusing a running camd, its sensor state (exposure, focus) is reused too.

The camera control socket is `/data/kern/camd-ctl.sock` (mode 0600):
`E` exposure+gain (4 bytes), `G` digital luma gain, `V` VMAX, `F` manual
focus step, `A` release manual focus, `R`/`r` full/cached refocus, `q`
snapshot (exposure, gain, luma).  `q` is what the bridge uses to start
each preview from the sensor's current state.

## 8. Troubleshooting

| symptom | cause/fix |
|---|---|
| adb absent after boot | expected in the sealed image; run `start-adb` in TWRP terminal |
| no serial output | `stty -F /dev/ttyUSB0 115200 raw`; run `start-serial` |
| `adbd status 255` on sideload | `/sbin/recovery` symlink missing or `/system/bin/sh` missing |
| TWRP and kern both draw | `start-kern` did not wait for `recovery` to exit; stop TWRP, wait, or kill the residual process |
| camera no preview | `/lib/firmware/cpp_firmware_v1_2_0.fw` zero/missing; `dmesg` CPP version `deadbeef` means empty firmware |
| `dtb not found` | built with `zImage`, not `zImage-dtb` |
| bootloop after wipe | charger auto-boots Android; Android `/system` broken; enter bootloader → Recovery |
| TWRP/Kern text tiny or offset | framebuffer 1080×1920 stride 4352, not 4320; use the pan/commit path |

## 9. What is deliberately not here

* no Android source tree;
* no ESP-IDF target build;
* no Python/MicroPython;
* no Wi-Fi/Bluetooth/cellular drivers or firmware;
* no SD card or file-browser in the delivered UI;
* settings/PIN under `/data/kern` as in Krux; firmware read-only, no seed storage;
* no kexec and no second kernel in the wipe path.
