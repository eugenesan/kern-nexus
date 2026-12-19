# kern-nexus — state of the port

**Date:** 2026-12-18 (in-binary PID 1 supervisor + `INIT_ON_FREE/ALLOC`;
`qcom_wipe_early` moved to `start_kernel` before `setup_log_buf`;
kernel configs reduced to one minimal `savedefconfig` per variant in
`components/linux/configs/`, profiles/`apply-defconfig.py` and build
config checks removed — see `kernel.md` / `components/nexus5/README.md`.
Earlier 2026-12-17: odudex/master moved: kern rebased onto `f2028ee`
and both kern and outer histories squashed by topic since the last
push; unified `../linux` migration landed: 7.3 is the main/default
kernel, 6.16 + 3.4 retained, `mainline-k1` folded back into `master`
— see §8.  Earlier: masters rebuilt 2026-12-08:
sealed-store/pairing parked; Verify Device State + trusted-card
identification + pre-power-off fingerprint added; ACM dev console.
Dec 9: seed-entry/keyboard UI tuning finished in the simulator and
squashed — see §8).  This is the short, current
picture and the new-session entry point; [design.md](design.md) is the
design, this document is what is true today.

| | |
|---|---|
| outer tree | `master` — 12 topic commits since last push, rebased/squashed 2026-12-17 (see §8) |
| kern subtree | `kern/master` — 28 topic commits on `odudex/master` `f2028ee`, rebased/squashed 2026-12-17 (see §8) |
| linux (shared sibling) | `../linux`: **7.3** `qcom-msm8974-7.3.y-wipe` (default), 6.16 `qcom-msm8974-6.16.y-wipe`, 3.4 `airgap-cam-wipe` — no `linux/` submodule |
| dev image | `artifacts/kern-nexus-recovery-dev.img` (published dev build; fresh build outputs land in `/tmp/kern-nexus/` first) |
| release image | `artifacts/kern-nexus-bare-release.img` (published sealed build; recovery is dev-only) |
| device | `0643efdcf0eca63a`, TWRP recovery, `fastboot boot` for dev images |
| build output | `/tmp/kern-nexus` (`KERN_NEXUS_BUILD`); nothing is written into the checkout |

The squashed masters have **not been pushed yet** (see §8).  Push the
submodules first with `--force-with-lease` where rewritten, then the outer
repo — only when told to.

## 0. Session start (absorbs the old agent-bootstrap prompt)

Read this file first, then [design.md](design.md), then the detail document
for the area (`build.md`, `hardware.md`, `bitcoin.md`,
`kernel.md`, `camera.md`).  The hard rules in the repo-root
`AGENTS.md` are canonical when summaries differ:

* LG Nexus 5 (`hammerhead`, ARMv7-A hard-float), one static binary.
  Kernels build from the shared `../linux` tree: **7.3** default/main,
  6.16 and 3.4 retained (--kernel; switch the shared checkout's branch,
  the builders validate it).  No Python/MicroPython, no network
  stack/Wi-Fi/Bluetooth/cellular; NFC is the only wireless interface.
* Never flash `boot`.  Dev images are `fastboot boot`ed; the delivered image
  goes to `recovery` (`mmcblk0p20`).  Sealed images hide `adbd`; use
  `start-adb` / `start-serial`.
* Start kern only from a complete power-off with the USB cable
  disconnected (design §10, "Boot hygiene") — not from warm/panic/
  charger-boot transitions out of Android.
* Settings/PIN live in `/data/kern` as in Krux; never persist seeds or
  plaintext secrets.  Build products go under `/tmp/kern-nexus`, never into
  the checkout — except published final images, which live at
  `artifacts/kern-nexus-{dev,release}.img` (each publish overwrites
  the previous image; see `artifacts/README.md`).
  For heavy development, build the kernel with WIPE disabled
  (`scripts/build-kernel.sh --no-wipe`) so reboots/power-off requests in
  test loops can't trigger the wipe power-off path (§4).
  Kern changes are committed in the `kern/` fork; the outer
  repo records the new submodule pointer.
* Standard Bitcoin uses SHA256; XBT uses BLAKE2b block/PoW with the same
  tagged-SHA256 unified sighash.  Validate the 166 vectors first; do not
  invent XBT constants.  Copy only necessary components from `../krux-nexus`
  and record the source commit/deviations in `components/<name>/README.md`.

Where things are: `components/nexus5/` is the Linux/ARM platform (BSP, camera
bridge + AE/AF in `app_video_camera.c`, main loop); `components/` holds
`camera` (camd), `nfc`, `seedkeeper`, the `nexus5` platform,
`init-stub` (boot/ramdisk), kernel configs under `nexus5/` and
`bitcoin` (sighash generator) (`components/xbt/` was dropped);
`kern/` is the pinned kern fork (our additions: unified sighash in
`main/core`, Y8 scanner/entropy pages, `main/pages/seedkeeper/*`);
`components/init-stub/`, `components/nexus5/kernel-configs/`, `scripts/`
are boot/build; the kernel tree is the sibling `../linux`
(no `linux/` submodule).
The camera RE archive now lives (ignored) under
`artifacts/camera-re-archive/` — not part of the build; distilled facts
are in `camera.md` §9 before changing the camera stream lifecycle.

Device loop: the device is often in fastboot.  `fastboot boot
…-release-audit.img`, wait for recovery/adb, then start kern (see §4 and
`build.md` §6–7).  Touch injection over adb (`ktap`) is
unreliable — verify UI flows from a screenshot (a missed tap can open the
power dialog) or ask the operator.  kern+camd keep CPU/ISP busy: the device
is battery-sensitive, so don't leave a camera page open unattended.

## 1. What works

| area | state |
|---|---|
| boot/image | TWRP ramdisk + kern, standard/dev modes, `start-kern`, seal hides adb; `check-airgap` and `security-check` pass |
| kern UI | display (fbdev + MSM commit), touch, keys, PIN/settings in `/data/kern`; physical power button: single-press screensaver toggle (400 ms delayed engage), double-press locks from any screen (design §11) |
| camera | Y8 960×1280 frames; AE, AF, tap-to-focus, −/+ exposure, exposure/focus sliders; entropy preview with its own −/Focus/+ controls and 1:1 crop |
| front camera | MT9M114B path exists in camd (`front` argv, kernel programs the sensor) but is **untested/unsafe** — see §2 |
| in-process camd | `KERN_CAMERA_IN_PROCESS` ON for bare builds: single `camd` daemon linked into kern and exec'd as `--camd`; 6.16/7.3 use its `camd_v4l2.c` transport in the same binary (no separate daemon binary); sockets unchanged (§5) |
| bare variant | kern-as-PID1 on a bare kernel (merged): self-mounts proc/sysfs/devtmpfs, firmware servant, Vol+ gate, cache `/data`; dev shell+busybox / release shell-less; camera+QR verified (design §10) |
| QR | `k_quirc` on the Y plane, multi-part (UR/BBQr), auto-refocus after 15 silent frames, fresh-frame gate |
| NFC | BCM2079x NCI/ISO-DEP/APDU; SeedKeeper applet v0.1 with secure channel |
| SeedKeeper | load, new seed from card, backup to card, list, per-secret properties, delete, card info, free space, identify card (standalone words + NEW flag, SC-only, recommended from PIN screens); cards trusted, PIN-first single presentation per operation; card asked for when the write is ready |
| Analyze Device | About page: whole-device fingerprint (stored state only) + GPT-located hashes (raw aboot/GPT, logical boot + `Recovery (logical, not .img)` (both logical rows labelled not .img)), kern files hash, lock flag, Boot reason parsed from `/proc/cmdline` (preferred `androidboot.bootreason=`), BCB request snapshotted before clear (`bootloader`/`boot-recovery`/wipe tokens) and Boot hint heuristic (fastboot/recovery/boot/unknown) — white names, green words, short ids/full SHA-256. Build prints matching file/logical SHA-256 and 4 words via `scripts/image-fingerprint.py`; no manifest/cache/misc rows. Runtime display is diagnostic only; trusted check is RAM-booted (`fastboot boot`) run (design §11) |
| Power-off fingerprint | every explicit power-off confirm dialog shows 4 fingerprint words (~44 bits, green, filled in async; Yes always powers off immediately) (design §11) |
| ACM dev console | bare dev shell also on USB `/dev/ttyACM0` via the android gadget (`kern_bare.acm=0` opts out); poll-multiplexed with UART (design §10/build.md) |
| unified sighash | digest in `kern/main/core`, PSBT signing (ECDSA + taproot key/script path), `UNIFIED\|ALL` gate + label, 166 vectors |
| host tests | `scripts/test.sh` (sighash, SeedKeeper incl. applet-emulator flows, cUR out-of-tree, QR/k_quirc and kern suites) |

## 2. Known limitations and rough edges

* **At-rest PIN/backup security is NOT guaranteed on Nexus 5 (audit
  note)**: no hardware root of trust and no real eFuse here — the PIN
  verifier, its HMAC salt key, fail counters and settings are plain
  files on the cache partition (`/data/kern/nvs/`), and stored
  backups (KEF envelopes in `/data/kern/flash/`) are bounded only by
  their backup-password entropy against offline attack on a copied
  file. Anyone able to copy `/data` can brute-force the PIN offline
  and bypass counters/delays. Detail: design §11 audit note.
* **SD/file UI hidden (2026-12-08)**: SD menu entries are removed
  (no SD slot on Nexus 5); storage code retained for upstream parity.
* **Userspace wipe (mostly done 2026-12-08)**: port components now
  scrub session secrets (SeedKeeper select/init + cleartext APDU,
  NFC queue slots, camd/bridge frame buffers on stop/exit,
  framebuffer smem at boot/power-off in all contexts).  Residual:
  the Linux-port UI stack is not scrubbed on lock (`scrub_unused_stack`
  is ESP-only); owners scrub their buffers, dead frames may retain
  copies until overwritten.  The kernel wipe still does not cover
  reserved memory (framebuffer carveout scrubbed by BSP above).
* **Panic-path stale frame (bare)**: a panic/watchdog warm reboot does
  not set the wipe marker, and fbdev smem is a reserved carveout the
  free-page wipe skips anyway; the previous frame stays on the panel
  during the next kernel boot until PID1 clears it (~4.6 s).  Orderly
  paths clear explicitly (design §10); closing the panic window would
  need an early clear in the mdss probe.
* **camd is a separate process by default** (`/opt/kern/camd`, spawned at
  boot, unix sockets + shared memory); the in-process Stage 1 variant
  exists behind `KERN_CAMERA_IN_PROCESS` (default OFF, §5).  The old
  bench/profile/debug-dump/register-poke paths were deleted 2026-12-06.
* **SeedKeeper SC-init RF timeouts (B2)**: the JCOP's 0x81 computation
  (ECDH + 2× ECDSA, ~0.3–0.9 s) sometimes exceeds the BCM2079x frame-waiting
  allowance; the chip reports `CORE_INTERFACE_ERROR` status `0xB2`
  mid-exchange. Coupling-dependent (weak coupling → slower card clock):
  retry cycles with Preparing/Tap/Detected cues usually land one attempt;
  card position/steadiness matters more than protocol code (all vendor
  config arrays verified byte-identical to krux-nexus). Hold position
  is empirical (touching vs ~4 cm standoff both seen flaky at times;
  coil-center XY and steadiness matter most). A/B experiment on the
  Dec 7 base (`184dfcd`/`da597fc`, PIN-first) confirmed core flows
  (list/delete/load) work there — same B2s, absorbed by unbounded
  in-hold retries — while Backup/New fail in both vintages
  (pre-existing, never device-tested then). Decision 2026-12-08:
  identification removed from operations (PIN-first single
  presentation); standalone Identify Card entry + PIN-screen tip
  instead (design §11). Light rediscover reactivates (no power
  cycle) so SC-init retries cycle in ~1 s inside one hold, falling
  back to bounded prepare+wait. Prepare-before-prompt; cancel
  sticky per operation; transceive fails fast on dead links.
* **Front camera (MT9M114B) is unsafe to try casually**: camd's `front`
  argv path (`kernel_programs_sensor=1`, `front_cmd_count=0` lets the
  kernel's `mt9m114b` driver write its own tables) was live-tested
  2026-12-06 (`camd 1280 720 … front 0 …`, stream/mode state 0).  The
  device dropped off USB and watchdog-rebooted (to Android, then
  fastboot); no front-camera log survived.  The rear path recovered
  normally on the dev image afterwards, and the shipped launch argv is
  `rear`, so the product path is unaffected.  Do not retry without an
  instrumented kernel, serial/kmsg logging that survives the crash, the
  dev image ready for `fastboot boot`, and one variable changed at a
  time (see `hardware.md` §5.5).
* **Logs go to `/dev/kmsg`**, including SeedKeeper secret labels/ids (no
  PIN/passphrase/mnemonic values were found in the log calls).  Metadata
  leak only, but keep new log lines value-free.
* **Legacy mbedTLS SHA-256 streaming is wrong in the ARM build**
  (verified on-device 2026-12-11: `"abc"` → `47503433…` via the legacy
  `mbedtls_sha256_*` streaming API, correct `ba7816bf…` via PSA).
  `device_verify` therefore hashes via PSA.  Library-internal one-shot
  callers (SeedKeeper secure channel) work in practice; do not add new
  external streaming users of the legacy API pending investigation of
  the library build (mechanism unresolved; PSA path verified).
* **Persist filesystem is ext2 (no journal)**.  BusyBox 1.36.1's
  `mkfs.ext2` has no ext3/ext4 mode (`-j` is a no-op stub, verified
  on-device via superblock flags; no extents/journal are created).
  Power loss mid-write can corrupt the cache fs → mount fails → ramfs
  fallback (recoverable via Wipe Flash reformat).  A journalled format
  needs a real `mkfs.ext4` binary (e2fsprogs) in the ramdisk; the
  mkfs candidate order in `bare_format_partition` already prefers it.
  `BLKSECDISCARD` is also unsupported on this eMMC/kernel, so wipes
  zero-fill the 259 MiB cache (~10 s, UI blocked behind the progress
  dialog) before formatting.
* **Scan throughput is decode-bound**: 4 fps in a dark room, under 1 fps
  on a dense code.  AF sweeps are therefore slow; the scanner's design
  (tap = full sweep, cached sweep on the second request) absorbs it, but a
  performance pass is still open.
* **First-preview AE** was fixed by seeding from the sensor's cached
  exposure and ignoring the settling frames; the settings default is now
  180.  If a device has an old stored `ae_tgt` (80), the picture is dark
  until the Exposure slider is moved.
* **Development switch** `/data/kern/dev_no_sleep` exists in the tree
  (`settings.c`) to keep the device awake while testing; it must not be
  present in a delivered `/data`.
* **Docs** were consolidated 2026-12-06: this file absorbed the session
  prompt, `design.md` replaced the blueprint, and the dated records
  (safe points, Stage 1 experiment, 2026-12-06 review, portability
  assessment, old bootstrap) live in `docs/archive/`.

## 3. Design decisions that are easy to get wrong

* **AE/AF live in the bridge** (`components/nexus5/app_video_camera.c`),
  not in camd: Krux's controller ported to C, with a settle window after
  each change, a two-frame same-side gate, locking, and a manual hold of
  ~5 s.  camd only applies exposure/gain/luma and reports the sweep flag.
* **AE is seeded from the sensor, not a default**: camd caches the
  exposure/gain it last applied (read from the registers once at startup,
  before streaming) and answers `q` on the control socket.  Do not read
  camera registers from the control thread while streaming — the CCI bus
  is shared and the writes start failing.
* **The first frames are ignored** (3) because the sensor is still
  settling; the AE target default is 180.
* **A new frame client never gets a stale frame**: camd serves a frame
  only if it was published in the last 300 ms, otherwise the page waits
  for the next capture.  This fixed both a false QR detection and the
  start-of-preview brightness dip.
* **SeedKeeper card order**: PIN → (label/passphrase) → "tap the card" →
  write.  Every write attempt — including a retry — re-selects the applet
  and re-logs in.  `6E00`/`6D00` mean "the applet is not selected" and are
  treated as a lost session wherever a retry is allowed.
* **The card page owns a cleanup hook** (`seedkeeper_page_set_cleanup`)
  that runs before its screen is deleted; a flow's widgets must be
  destroyed there, not after (`lv_label_get_text(NULL)` is a `while(1)`).
* **Camera entropy page takes Y8**: 1:1 central crop, flipped 180°, L8
  image, 256-bin entropy estimate, digest over one byte per pixel.
* **Display commits on `LV_EVENT_RENDER_READY`, page 0** (`yoffset = 0`);
  trusting the live yoffset can show the empty second page.  The port also
  resets the panel page before LVGL maps the framebuffer
  (`bsp_display_start`), so a stale recovery page 1 is never shown as a
  lit black screen.
* **Shipped camd argv is `rear`**; the `front` argv is a lab path only
  (see §2).  The bridge's state files (`/tmp/kern/stream`, `/tmp/kern/mode`
  and friends) select the ISP source/mode, so a front-camera experiment
  must set them deliberately, not inherit rear values.
* **SPIFFS never formats on mount failure** (`format_if_mount_failed =
  false` in `storage.c`): a mount error is reported, not erased.
* **Bare is a build variant, not a fork** (design §10): everything bare
  sits behind `KERN_BARE_INIT` (default OFF = shipped build unchanged,
  BSP framebuffer clears included); the kernel differs only by
  build-time profile/flags (devtmpfs, wipe) into separate build dirs.

## 4. Verification recipes

```sh
# host tests (no device)
bash scripts/test.sh                      # includes cUR's suite
bash scripts/build-cur-tests.sh           # cUR alone, built from a copy in /tmp
# (bip138/core need host mbedTLS; they are skipped without libmbedtls-dev)

# full build (kernel, mbedTLS, zlib, kern, camd, images)
bash scripts/build-all.sh

# dev boot without writing a partition
fastboot boot artifacts/kern-nexus-recovery-dev.img
# then, from TWRP's adb:
adb shell /sbin/start-kern

# deploy a new kern/camd while testing
adb push /tmp/kern-nexus/kern-nexus /opt/kern/kern-nexus
adb push /tmp/kern-nexus/camd /opt/kern/camd
adb shell 'chmod 755 /opt/kern/kern-nexus /opt/kern/camd;
           kill -9 $(pidof kern-nexus); kill -9 $(pidof camd);
           rm -f /tmp/kern/camd.sock /tmp/kern/camd-ctl.sock;
           /sbin/start-kern'
```

Smoke tests (2026-12-06, dev images): full pass on the pre-squash build
(boot, main menu, QR scan/parse, SeedKeeper hub PIN screen, load PIN →
progress → Cancel → back to load menu, New Mnemonic → From SeedKeeper →
PIN → back — the return-callback bug this caught is fixed in kern); the
post-squash rebuild (identical kern tree) re-verified boot + QR
scan/parse on device.  Still worth a human pass post-squash: entropy
capture, a full SeedKeeper card write/read with a real card, and every
menu that uses `ui_nav` push/pop.

**Heavy development — WIPE disabled.**  The power-off RAM wipe is a
release feature: with it enabled, a power-off request takes the
wipe-reboot path and the phone ends up powered off, which fights
reboot-heavy test loops.  While developing, build the kernel with wipe
disabled (`KERN_NEXUS_BUILD=/tmp/kern-nexus bash scripts/build-kernel.sh
--no-wipe`, or `KERN_WIPE=0` through `build-all.sh`); the switch is
kernel-side (`CONFIG_MEMORY_WIPE*`), kern itself has no wipe toggle.
Publish/ship only wipe-enabled images (the kernel build prints and
verifies which mode it produced).

**Publishing.**  The image builders publish directly:
`scripts/build-image-recovery.sh --dev|--release` (and
`scripts/build-image-bare.sh --dev|--release` for the bare variants)
copy the fresh image to `artifacts/kern-nexus-<name>.img`,
overwriting the previous file (no archiving).  `build-all.sh`
publishes both recovery variants.  `--no-publish` skips the copy.

Camera control socket (`/tmp/kern/camd-ctl.sock`, mode 0600) commands:
`E` exposure+gain (4 bytes), `G` digital luma gain (1), `V` VMAX (2),
`F` focus step (1), `A` release manual focus, `R` full refocus,
`r` cached refocus, `q` snapshot (returns exposure, gain, luma).

## 5. camd inside the kern binary (Stage 1 done, Stage 2 optional)

Today's shipped shape is the external daemon: `camd` is a static binary
spawned by `app_video_init_once`; the bridge reads frames from
`/tmp/kern/camd.sock` (one ~1.2 MB Y8 copy per frame) and controls it over
`camd-ctl.sock`.

**Stage 1 (implemented, default OFF).**  With
`-DKERN_CAMERA_IN_PROCESS=ON`, `camd.c` is compiled into the kern binary
(`-Dmain=camd_main`, `KRUX_RELEASE=1`) and launched as a
`fork()`+`execv("/proc/self/exe", "--camd")` child instead of
`/opt/kern/camd`; `app_video_start()` respawns it if it exits.  Sockets,
frame format (Y8 960×1280), the 300 ms fresh-frame gate and the AE/AF
controller are unchanged.  Verified on hardware 2026-11: fresh frames,
full refocus, QR and entropy preview, no fd leak.  Build command and log
dumping (`camera_log_dump`, runtime/child logs under `/tmp/kern/`,
runtime log capped at 256 KiB) are in `build.md` §3.
Caveat: `-Dprintf=kern_camera_log` must not be used for `camd.c` (GCC
optimizes the calls away); lifecycle logging uses explicit calls.

**Stage 2 (not done).**  Replace the socket frame service and control
socket with direct calls and an internal publish (ideally zero-copy from
`latest_y` into the scanner's pool), move the AE/AF controller behind the
same functions, and drop `/opt/kern/camd` from the ramdisk.

**Risks** (unchanged): fault isolation is lost (a camera/ISP fault kills a
daemon today, not the signer); in-process pipeline restart is fragile
(STREAMOFF/STREAMON can leave ISP write masters held); blocking ioctls
(CPP/PPA/CCI) must stay off the UI thread; standalone logs/sockets aid
debugging; an internal queue must drop frames deliberately.

**Gains**: one binary to build/sign/deploy, no socket permissions, no
per-frame copy, no orphaned daemon, and a cleaner base for scan
performance work.

## 6. Repository layout decisions (2026-11-15)

* `components/` stays the home of the target components (`camera`, `nfc`,
  `seedkeeper`; the unwired `xbt` research component was dropped
  2026-12-06).  They are Linux/ARM-specific in this tree;
  if they are ever moved into `kern/`, guard them per target and do it as
  one deliberate move.
* `components/nexus5` stays outside `kern/`: it is the Linux/ARM build
  and platform layer; folding it into kern's ESP-IDF build is possible
  (the simulator is precedent) but not worth the merge friction while
  the camera is still being integrated.
* The 166-vector unified-sighash host test lives in kern's core suite
  (`kern/main/core/test/test_unified_sighash.c`,
  `test_unified_sighash_vectors.c`, built by `scripts/test.sh`); its
  generator is `kern/tools/gen_unified_sighash_vectors.py`.  (The
  former outer `components/unified-sighash/` was dropped once the
  generator moved into kern.)
* `components/init-stub` is recovery-ramdisk glue only (kern-init
  stub, ramdisk builder, runtime scripts; see its README), not a kern
  component and unused by the bare shipping path — boot-image packing
  lives in `scripts/make-boot-image.sh` + `scripts/bootimg.py`.  The
  `kern-init` binary is built into `$KERN_NEXUS_BUILD`, not into the
  component tree.
* cUR is an upstream submodule and is left unmodified.  Its host test
  suite is built from a copy under `$KERN_NEXUS_BUILD/cur` by
  `scripts/build-cur-tests.sh`, so `src/obj` and `src/libur.a` are never
  written into the checkout.  The firmware build compiles cUR's sources
  through CMake and does not use that Makefile.

## 7. Next tasks, in order

(The phase-by-phase bring-up plan, including its test matrix, is archived
at [archive/bringup-plan.md](archive/bringup-plan.md); the still-open items
from it are the ones listed here.)

1. **Userspace wipe of port buffers** — *done 2026-12-08* except
   the Linux-port stack scrub (residual, below): SeedKeeper session
   secrets scrubbed at select/init + cleartext APDU scrubbed after
   SC wrap; NFC queue slots scrubbed on pop/clear; camd frame
   buffers (`latest_y`, bounce, shm) scrubbed on quiesce/exit;
   bridge frame buffer scrubbed on stop/realloc; framebuffer smem
   scrubbed at boot and power-off in all contexts (was bare-only).
   Residual: the UI thread stack is not scrubbed on lock on the
   Linux port (`scrub_unused_stack` is ESP-only); secret buffers
   are scrubbed at their owners, dead stack frames may retain
   copies until overwritten.
2. **Hide SD/file entries** — *done 2026-12-08*: SD menu entries
   removed (backup, load, descriptor loader, scan export,
   registered-descriptor save).  Storage code retained for
   upstream parity; no SD slot exists on Nexus 5.
3. **Front camera** — *parked 2026-12-08*: diagnose the 2026-12-06
   watchdog crash in isolation (instrumented kernel,
   crash-surviving logs) before any retry; then decide whether to
   keep or delete the `front` argv path.  Shipped launch is `rear`;
   no user impact.
4. **camd Stage 2** (§5) — *explained, not scheduled*: replace the
   socket frame service + control socket with direct calls and an
   internal (ideally zero-copy) publish, drop `/opt/kern/camd`
   from the ramdisk.  Gains: one binary, no per-frame copy, no
   socket permissions, cleaner base for scan performance.  Costs:
   fault isolation lost (camera fault kills the signer), fragile
   in-process pipeline restart, blocking ioctls must stay off the
   UI thread.  Stage 1 (same binary, exec'd child) already
   captures the deployment simplicity; Stage 2 only if the
   per-frame copy or daemon lifecycle becomes a measured problem.
5. **Bare variant**: exercise SeedKeeper/NFC flows on the bare build
   (cache `/data`) before relying on it beyond camera/QR testing.
6. **Scan performance** — *parked 2026-12-08*: the decoder
   dominates; consider decoding fewer frames per second on
   purpose and reusing the preview path.  Revisit only with a
   measured need (Stage 2 would be the enabler).
7. **Sealed release**: flash the release image to `recovery`, verify the
   power-off wipe trace on serial (operator-directed; the dev loop stays
   `fastboot boot`, no power-off in automated smoke tests), confirm no
   `dev_no_sleep` in `/data`.
8. **Duplicate-secret window** — *explained, decision: accept*:
   backup writes are not idempotent — if the card stores the secret
   but the response is lost (card pulled, RF error), a retry stores
   a second copy under (usually) the same label.  Impact is benign:
   identical secret content, extra card slot consumed, list shows
   two entries.  The user deletes the duplicate by id from the
   list.  Automatic merge/detection by label was considered and
   rejected: label equality is not secret equality, and silent
   deletion near a backup is riskier than a visible duplicate.
9. **XBT**: activation height/network constants (blocked; do not invent).
10. **Push** the squashed masters (§8) when told to.
11. **Cache wipe + remaining smoke tests**: delete the parked
    sealed state via the dev CLI (UART or ACM), then confirm
    clean first-boot; Analyze values vs host-computed hashes.
    Trusted-card flows, Analyze page/dialog, ACM and fingerprint
    stability across reboots are device-verified 2026-12-08
    (design §11).  Follow-up review dispositions:
    `archive/research/kern-nexus-followup-review.md`.
12. **Parked feature branch** `feature/sealed-vault-pairing-20261208`
    (outer + kern): sealed store + enforceable pairing, superseded
    by the master model in design §11.  Revive only in redesigned
    (simple PBE) form.

### TODO / parked (consolidated)

Everything deferred, in one place.  Un-park by moving the item
back into the numbered list above.

- [ ] **Front camera (MT9M114B)** — diagnose the 2026-12-06 watchdog
  crash in isolation (instrumented kernel, crash-surviving logs)
  before any retry; then keep-or-delete the `front` argv path.
  Shipped launch is `rear`; no user impact.  (§7.3)
- [ ] **camd Stage 2** — direct calls + internal publish replacing
  sockets; drop `/opt/kern/camd`.  Only if per-frame copy/daemon
  lifecycle becomes a measured problem; Stage 1 already captures
  deployment simplicity.  (§5, §7.4)
- [ ] **Scan performance** — decoder-bound; consider fewer decoded
  fps + preview reuse.  Stage 2 would be the enabler; revisit only
  with a measured need.  (§7.6)
- [ ] **Sealed vault (parked branch)** —
  `feature/sealed-vault-pairing-20261208`: Argon2d PIN-sealed bundle
  + enforceable pairing.  Superseded on master (design §11);
  revive only in redesigned simple-PBE form.  (§7.12)
- [ ] **TrustZone/QSEECOM as KEY5 analog (parked 2026-12-14)** —
  investigated and deferred: the kernel driver is generic (only
  hard-coded image is `cmnlib`; app names/protocols come from
  Android userspace, not in-tree); dev builds retain
  `CONFIG_QSEECOM=y` for bench experiments, release strips it.
  A TEE-backed key (Keymaster TA) would need TA images shipped in
  the ramdisk + a client protocol implementation, and the unlocked
  bootloader caps the trust gain over the file-backed KEY5.  See
  design §10 (LPASS/VENUS/QSEECOM bullet).
- [ ] **KDBX-method envelope** — optional later task: reuse the
  parked branch's AES-GCM (or KDBX outer construction) for
  backup/store encryption; not required for `.kdbx` file format.
- [ ] **Linux-port stack scrub on lock** — `scrub_unused_stack`
  is ESP-only; implement for the UI thread (owners already scrub
  their buffers; dead frames retain copies until overwritten).
  (§7.1 residual)
- [ ] **XBT activation height / network constants** — blocked;
  do not invent.  (§7.9)
- [ ] **Sync the Signed PSBT export approach with the strategy of
  other exports** — signed-PSBT export auto-numbers
  (`signed-<stem>-N`) and never overwrites, while mnemonic/descriptor
  saves prompt on conflict (overwrite or abort).  Pick one consistent
  conflict strategy across flash exports.
- [ ] **External storage via USB OTG (parked exploration)** — wire
  USB mass storage into the upstream SD-card functionality
  (`/sdcard` locations) on Nexus 5.  Kernel already has DWC3+xHCI
  host and USB_STORAGE/SCSI/SD compiled in; missing: `CONFIG_VFAT_FS`
  and exFAT are unset (symbols exist in the 3.4 tree), OTG role
  switching is unset (`CONFIG_USB_OTG`/`USB_MSM_OTG` off; dwc3-otg
  is in source), bare userspace has no partition scan/mount
  management (devtmpfs gives nodes; the GPT parser from
  device_verify is reusable; mount target would be the sim_sdcard
  root, currently a plain directory on cache), and SD UI entries
  are hidden in the fork.  Upstream ESP uses an SDMMC slot via
  FATFS — no USB-MSC support to port, so this is Nexus-specific
  work.  Debug constraint: the one USB port is gadget XOR host, so
  ACM is unavailable while storage is active; UART shell remains
  usable for debugging.
- [ ] **Relaunch/push-kern two-kern race (parked 2026-12-13)** —
  the native-shell `relaunch` execs the pushed binary in the
  serial shell child, while the running kern UI lives in PID 1,
  so both instances run at once (contending fbdev/touch/camd;
  recovery is a complete power-off + fastboot boot).
  `push-kern.py` also races its post-transfer md5 capture (the
  binary itself transfers intact; verify md5 in a fresh shell
  session before relaunch).  Fix direction: PID1-coordinated
  relaunch — shell posts a request (signal/file) that the PID 1
  main loop acts on by stopping the UI/camd and execve()ing from
  PID 1 itself — or refuse relaunch while the UI is alive.
  Observed during the 2026-12-13 PSBT load test.
  Also: `uart_exec.py`'s reboot resync (`exit` first) confuses the
  native shell — power-cycle to fastboot manually; shell `reboot`
  is likewise unreliable (user-confirmed 2026-12-13).
- [ ] **Save unsigned PSBT to flash (candidate)** — the review
  flow has no pre-sign save/export, here or upstream (upstream
  `scan_psbt_review.c` likewise has no save; the export choice is
  post-sign only).  If wanted: a review-screen entry writing the
  current PSBT bytes through the existing export writer before
  signing.  Not implemented (checked 2026-12-13).
- [ ] **Post-wipe slider/state reset (minor)** — after Wipe
  Flash the settings/pin handles reopen fresh, so pages like
  brightness initialize from defaults while the panel keeps its
  hardware level until moved (observed 2026-12-13).  Cosmetic;
  consider re-applying the persisted brightness after wipe.

## 8. Branches, safe points and rollback (current)

Squashed lines (2026-12-06), then the 2026-12-07 security-audit
work re-based on 2026-12-08: sealed-store/pairing work parked on
`feature/sealed-vault-pairing-20261208`; masters rebuilt from the
pre-audit bases with only the independent audit fixes re-ported,
plus trusted-card identification and Verify Device State.

| repo | current | base | backup (pre-squash) |
|---|---|---|---|
| outer | `master` (`5dbdf33`) — 12 topic commits since last push `2bf63fc`, squashed/remapped 2026-12-17 (kern pointer `9a7ec08`); unified `../linux` migration included | `2bf63fc` | `backup/pre-squash-rebase-20261217` (`cc4c1c4`); `backup/master-20261212-pre-squash2` (`68300f0`) |
| kern | `master` (`9a7ec08`) — 28 topic commits directly on `odudex/master` `f2028ee` (23 previously-pushed topics rebased + 5 new topic commits), rebased/squashed 2026-12-17 | `f2028ee` | `backup/pre-squash-rebase-20261217` (`e90fce7`); `backup/master-20261213-pre-surgery` (`1b1f922`); `backup/master-20261213-pre-linearize` (`563a61c`); `backup/master-20261213-pre-cleanup3` (`5083000`) |
| feature (parked) | `feature/sealed-vault-pairing-20261208` outer `bc02cbf` / kern `403be9d` | — | sealed store + pairing (design §11) |
| linux (shared `../linux`, not a submodule) | 7.3 `qcom-msm8974-7.3.y-wipe` (`b703d748`, default) / 6.16 `qcom-msm8974-6.16.y-wipe` (`8c5c8f62`) / 3.4 `airgap-cam-wipe` (`39a848f5`) | 3.4 base `origin/lineage-23.2` `59eb6b5` | `airgap-cam-wipe-20261206` (same tip `47ba790`); former in-tree `linux/` submodule removed at integration |

History cleanup (2026-12-17): `odudex/master` moved to `f2028ee`
(31 commits past the old base `5494d6b`); kern's last 24 unpushed
commits were squashed into 5 topics (scanner/capture dims, scanner
refocus, Analyze Device, bip138 test, simulator stub) and rebased
onto `odudex/master` (23 previously-pushed topic commits replayed
too; conflicts resolved in seed editor, SeedKeeper/passphrase,
device verification, test.sh).  Outer's 57 unpushed commits were
squashed into 12 topics (BSP/bare, camera V4L2, camera binned/AE/AF,
display/cleanup, dual-kernel build, verify/ui, ../linux, bip138,
unified kernels, plus the new bip377/board-name port fix) with every
kern gitlink remapped to the rewritten kern history.  Rollback:
`git -C kern reset --hard backup/pre-squash-rebase-20261217`; outer
`git reset --hard backup/pre-squash-rebase-20261217` (both point at
the pre-rebase/squash tips).

Unified-kernel integration (2026-12-17): the `mainline-k1` branches
(outer + kern) are folded fast-forward into `master` and deleted
locally — there is one `master` again.  Kernels are named `3.4` /
`6.16` / `7.3` (or by branch) via `--kernel`, all built from the
shared `../linux` tree (`KERNEL_TREE`; switch its branch to match,
builders validate tip + cleanliness).  7.3 publishes the canonical
`kern-nexus-bare-{dev,release}.img`; 6.16/3.4 publish
`kern-nexus-bare-{6.16,3.4}-*.img`.  The old `mainline` selection,
`KERNEL_MAINLINE_TREE`, `build-kernel-mainline.sh` and the
`hammerhead-mainline*` config names are gone.  Kernel configs are now
single minimal `savedefconfig` files per variant in
`components/linux/configs/` (3.4, 3.4-dev, 3.4-recovery-dev, 6.16,
7.3); the profile/keep-list mechanism, `apply-defconfig.py` and
build-script config checks were removed.  Imported `../android-nexus`
porting docs live as historic records in `docs/archive/android-nexus/`.

Upstream PRs (2026-12-11): all three submitted PRs were declined;
the UI one with a request to split it. `master-upstream-ui` is
superseded by a stack on `odudex/master` `d20497f`:
`master-upstream-ui-general` (font ladder/title step-down/amber,
2 commits) → `master-upstream-ui-keyboard` (keyboard sizing +
lv_keyboard polish, 2) → `master-upstream-ui-editor` (seed
candidate strip/editor, 1). Stack tip tree is byte-identical to the
old combined branch (verified empty diff); every branch builds in
the simulator. Cover letters and issue drafts split into
`docs/archive/upstream-pr-ui-{general,keyboard,editor}.md` /
`upstream-issue-ui-{general,keyboard,editor}.md`. The USh/SK
branches are unchanged pending the decline feedback for those PRs.

Rollback to the pre-squash state:

```sh
cd /home/user/Develop/src/kern-nexus
git checkout master-20261206 && git submodule update --init kern
git -C kern checkout master-20261206
# linux needs no move: its backup is the current tip
```

Older safe points (pre-camd-integration snapshot `1292199`, the
2026-12-04 rebase map, verification evidence for each) are in
[archive/SAFE-POINTS.md](archive/SAFE-POINTS.md) and
[archive/STAGE1-CAMERA-IN-PROCESS.md](archive/STAGE1-CAMERA-IN-PROCESS.md).
Still in force: never flash `boot`; build products only under
`/tmp/kern-nexus`; any in-process camd work stays behind
`KERN_CAMERA_IN_PROCESS` (default OFF) until fully device-verified.
