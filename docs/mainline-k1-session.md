# Mainline K1 session notes (2026‑12‑15)

Continuation context for work done on the `mainline-k1` branches
(kern‑nexus + kern submodule) against the mainline 6.16 kernel in
`~/Develop/src/android-nexus/linux` (branch `hammerhead/6.16`).
The long-form log with boot‑by‑boot evidence lives in
`android-nexus/docs/k1-progress.md`; this file is the kern‑nexus
side summary: what changed, where it lives, what can be ported
back to 3.4 `master`, and what state the tree/device are in.

## Branch map (all local, unpushed)

| Repo | Branch | Head | Notes |
|---|---|---|---|
| kern‑nexus | `mainline-k1` | `944f075` | mainline work + cleanup + dual-kernel build integration |
| kern‑nexus | `mainline-k1-diag` | `c7593bb` | pre-cleanup diagnostics preserved |
| kern‑nexus | `master` | (unchanged) | pins kern @ `e4735f4` |
| kern (submodule) | `mainline-k1` | `c92723b` | mainline work, cleaned |
| kern (submodule) | `mainline-k1-diag` | `5f188c8` | pre-cleanup diagnostics preserved |
| kern (submodule) | `master` | `e4735f4` | **restored** to pre‑mainline state |
| linux (android‑nexus) | `hammerhead/6.16` | `81e7f98f96b2` | mainline 6.16.12 + hammerhead port |
| linux (android‑nexus) | `hammerhead/7.3` | `0e62f0353a44` | 7.3.9 + hammerhead/IOMMU + early-boot wipe + warm-reset fix + battery/charger DT/fwnode fix (worktree `linux-7.3`) |

**⚠️ Working-copy warning:** keep the `kern` submodule on
`mainline-k1` when building mainline images (it is currently there).
Building against kern `master` compiles fine but silently produces
old capture/scanner code; check with
`git -C kern branch --show-current` / `git submodule update`.

bip138 submodule: untouched by this work (same commit `5d3cefb`
on both kern branches; its dirty working tree pre‑dates the
session and was preserved).

## What was done (commit order)

### Top‑line artifact (diagnosed + fixed)
Live camd log text (69 px segment, framebuffer row 0) traced to
PID1's stdout being `/dev/fb0` in bare boots: the exec'd camd
child inherited it and wrote `printf` lines as raw bytes into
the framebuffer. Fix (`d34fbb1`): child redirects stdout/stderr
to `/dev/console` before exec. Speculative BSP zeroing guards
were removed; `unbind_fbcon()` kept (no‑op on mainline kern
config where fbcon is compiled out; useful on 3.4).

### Diagnostic cleanup
`1998d1e` / kern `84de756`: removed the kmsg diagnostic helpers
added during bring‑up (camd/camd_ml/app_video + scanner/capture/
pipeline). Note: during removal the `shm_attach()` call was
briefly deleted with its log line — caught in diff review.

### Busybox spawn death (fixed, `f548555`)
Root cause: the classic `dup2(x, x)` trap. When the serial
transport fd lands on 0 (`open_serial` uses `O_CLOEXEC`, PID1's
stdin slot is free), `dup2(0,0)` is a no‑op that **keeps**
`FD_CLOEXEC`, so `exec` closed stdin and busybox exited on EOF
right after its prompt. Proven with probe binaries shipped as
`/bin/sh`. Fix: clear `FD_CLOEXEC` on fds 0/1/2 after dup2 in
`shell_busybox`, preset a sane termios for the child, restore
the transport termios after wait. Interactive busybox and
`scripts/screen-grab.py` now work end‑to‑end (UART and ACM).
Related: `cecefe4` (setsid + TIOCSCTTY for busybox) landed
earlier the same day and is part of the working recipe.

### Binned preview mode (publish 3.3 → 12.9 fps)
With no ISP/CPP in mainline CAMSS, software processing of the
full 3280×2464 frame capped publish at ~3.3 fps. Switched the
mainline camd path to the 3.4 shipped binned sensor mode
(1640×1232 → published 720×960): publish 12.9 fps, downscale
176→44 ms. Rig QR verified decodable from a binned raw frame
at best focus (camtest `sweepbin`, focus code 512) and
on‑device after the stripe fix below. Capture page crop made
runtime‑sized for 720‑wide frames (kern `a060786`).

### Green‑box striping (QR finder killer, fixed in `0b562fb`)
At 1.71× fractional downscale, some row segments contain no
green site and were skipped → dark stripe rows in the published
luma → quirc finder never located codes (host zxing also
failed). Fall back to all‑channel average for green‑less row
segments only (all‑channel box everywhere would alias worse —
see the existing comment at the generic sampler).

### AE adaptations for the raw domain
The inherited AE law was tuned for ISP‑tonemapped luma at
30 fps. Mainline adaptations (same law structure):
- Soft‑shoulder LUT in camd_ml (exponential asymptote 240,
  calibrated to p95≈190 at defaults) replacing the linear
  ×3 clamp that pegged highlights and limit‑cycled AE.
- `AE_SATURATED` 250→254 (clip branch no longer false‑fires
  on highlights).
- Tolerance 12→20, lock wake ±18→±30, factor clamps
  1.8/0.45 → 1.5/0.65, settle 800→350 ms, side‑count 2→3,
  manual hold 50→15 frames, frame delay 50→10 ms.
- Saturation‑aware walk‑down (×0.85 exposure steps, fine
  gain steps near target): level pegs at the LUT asymptote
  across a wide exposure range (sensor clip), then crashes
  through the deadband; gentle steps land in it instead of
  jumping over. AE now converges and locks at steady
  framing; recovery from full blockage takes ~5–15 s.
- Duplicate published frames are no longer re‑processed by
  the parent (frame_seq dedup) — re‑measuring the same frame
  ~5× had defeated AE's frame‑count hysteresis.

### AF adaptations
- Sharpness metric on native‑res bounce‑buffer greens
  (mainline only) instead of boxed 720p luma, plus
  settle‑window score averaging (3 frames): boxed‑luma
  scores were noise‑flat (±0.2 %) and peaked on noise.
- Range extended 45→72 steps (`cam_actuator.h`): close
  subjects (15–20 cm) focus beyond the vendor macro bound
  (code 565). AF settle 4→2 frames (final 3→2) in `0b562fb`
  predecessor (`a3e6f8f`).
- Scanner refocus gated on AE lock (`app_video_ae_locked()`):
  sweeps hold exposure, so sweeping into unsettled AE
  stalls recovery for the whole sweep. Budget 2→6 sweeps.

### Respawn robustness
- camd_ml STREAMON retry once after timeout; IMX179 driver
  retries timed‑out register writes (linux `8c103c2`). On
  respawn after idle quiesce the first sensor writes could
  hit a CCI timeout and abort the child (black preview
  until manual reopen).

### STREAMON hang / boot stall (investigated, not reproduced)
- STREAMON hard hang: extensive A/B boot loops (current
  kernel 4 boots + 8 cycles, pre‑GDSC kernel 3 boots,
  historical kernel+camtest combo 5 boots incl. delayed
  launches) — all clean. Features that changed since the
  wedges: camss‑video PM resume (`94f3e1d1`), scoped‑PM
  revert (`b3707ed8`), CCI GDSC power domain (`5847ab1f`).
  Exact camss73 mechanism unproven; bootloop harness (was in
  `/tmp/opencode/k1/bootloop.py`, tmpfs — may need recreating
  from `k1-progress.md` description) dumps D‑state stacks if
  it recurs.
- Early‑boot stall: log‑mined ~15 mainline boots; gaps are
  deterministic (fb0 @3.4 s → deferred‑probe retries @12.2 s
  → regulator cleanup @32.05 s). Not reproduced.

### camtest harness (android‑nexus `scripts/camtest.c`)
- `cycle2 DQBUF fail` fixed: requeue all buffers after
  STREAMON2 (vb2 STREAMOFF drops queued state) — camtest‑side
  bug, kernel was innocent.
- New `sweepbin` mode (binned + focus sweep) used for the
  binned decode proof above.

## Port‑back candidates for 3.4 (`master`)

Apply to kern‑nexus `master` (+ kern `master`) when convenient;
none are mainline‑only in mechanism:

| Change | Where | Port back? |
|---|---|---|
| Busybox FD_CLOEXEC clear + termios preset/restore | `bare_init.c shell_busybox` (`f548555`) | **Yes** — generic bug, same code path on 3.4 bare shell |
| setsid + TIOCSCTTY for busybox | `bare_init.c` (`cecefe4`) | Yes, harmless; likely unnecessary on 3.4 (transport already PID1 ctty) |
| camd child stdout → /dev/console | `kern_camera.c` (`d34fbb1`) | **Yes** — 3.4 bare PID1 stdout is also fb0; same leak |
| `unbind_fbcon()` in BSP | `bsp_nexus5.c` (`d34fbb1`) | Yes — stops printk drawing behind UI on 3.4 |
| Capture‑page runtime crop size | kern capture_entropy (`a060786`) | Yes — generic, no behaviour change at 800+ widths |
| Scanner refocus gate on AE lock | kern scanner_engine + `video.h` | Yes — generic improvement |
| Parent skip already‑processed frames | `app_video_camera.c` (`0b562fb`) | Yes — generic, transport‑independent |
| Scanner trigger 15f/5s → 8f/3s | kern scanner_engine (`3348d92`) | Careful — tuned for ~3–13 fps; at 30 fps the elapsed gate dominates, effect is minor either way |
| kmsg diagnostic removal | kern‑nexus `1998d1e`, kern `84de756` | **No** (wholesale) — removes diagnostics 3.4 users may want; cherry‑pick only if a specific line is a problem |
| AE/AF timing constants, LUT, saturation walk, AF raw metric, binned mode | camd/app_video/camd_ml (`a3e6f8f`, `0b562fb`) | **No** — tuned for no‑ISP software pipeline at 3–13 fps; 3.4's ISP‑fed constants are correct there |

## Current state / remaining issues

- Device (last boot): mainline85 (binned + all above) —
  QR decodes at steady framing, AE locks at steady framing,
  publish ~13 fps fresh. AF peak reliability at close range
  still marginal (scores flat even on raw greens at
  expo‑held sweeps); recovery from full blockage ~5–15 s;
  perceived display lag ~2 s despite fresh publish (display
  path contention unmeasured — parent prof counters exist
  behind the temporary diagk in `app_video_camera.c`).
- Temporary diagnostics were removed 2026‑12‑16 from the working
  `mainline-k1` branches (app_video `diagk`/profiling, scanner
  `diagk` + `decodeframe.raw` dump, camd ML frame/flat-sweep/socket
  listen logs).  Preserved on `mainline-k1-diag` branches and exported
  as `android-nexus/docs/patches/mainline-k1-diagnostics-{kern-nexus,kern}.patch`.
- Remaining work list (priority order, detail in
  `android-nexus/docs/k1-progress.md` “Remaining work”):
  OIS identification (SOLVED 2026‑12‑16: OnSemi LC898111A,
  EEPROM 0x50 reg 0x0700 = 0x01; OIS chip at 0x24 responds),
  proper `link_freq` (SOLVED 2026‑12‑16: 323.2 MHz computed
  from IMX179 PLL regs, same for binned/full; re-verified
  streaming on mainline101), EEPROM node (SOLVED 2026‑12‑16:
  24c64 8 KiB on CCI0 0x50 via at24 read-only, with a shared
  `camera-power` regulator platform driver so EEPROM reads
  power the module on demand; verified idle and during
  streaming on mainline105).  Remaining cleanup: temporary
  diagnostics still in tree. Parked: front camera (MT9M114B), GPU,
  Android 17 port, RAM‑wipe.  NFC beyond chip level is
  **tested/works** on mainline (user-confirmed 2026‑12‑16).
- `/tmp` is a 7.8 GB tmpfs shared by kernel objects, kern
  builds, images and logs — it filled to 96 % once; prune
  old boot images in `/tmp/opencode/k1` before parallel
  builds (copies remain in `android-nexus/build/`).

## Later session: 1080×1080 binned pipeline (mainline90‑92)

- Persistent `mode` knob now honoured on mainline (0=binned, 1=full).
- Binned mainline publishes centered **1080×1080** sensor-orientation
  frame 1:1 (demosaiced luma; `bc4c93b`).  Decoder reads it directly;
  kern preview uses `bsp_display_blit_l8_rot90cw()` into fb0 at
  y=420..1500 (1080×1920 panel) with single orientation transform,
  no LVGL scaling.  Capture page rotates 90° CW + 800² center crop.
  kern `21601d5`, `3f545d4`.
- AF settle time-based (120 ms + averaged frames) — fixed wobble at
  ~40 fps; scanner refocus cooldown starts at task start.
- Note for future merges: the 1080×1080 path assumes square frame
  geometry (native flag in scanner_engine); non-square full-res
  fallback keeps the old rotate+flip preview path.
- Verified on device: screen UR HD / UR MD animated / BBQr medium
  decode almost immediately; BBQr HD untested (no code available).


## Power audit, cleanup and build integration (2026‑12‑16)

### Idle power / CPU findings (mainline105)

- CPU load is ~0.2–0.5 %; all 4 cores spend ~99.7 % in `cpu-spc`
  (WFI ~6 s / 480 s).  No cpufreq sysfs: `ARM_QCOM_CPUFREQ_NVMEM` is
  off and DTS lacks krait-cc/HFPLL/CPU OPP data, so CPU/L2 frequency
  and voltage stay at bootloader settings.  No system suspend entries.
- The device stayed warm mainly because a dark/locked screen kept the
  display pipeline fully powered: backlight 0 but `fb0/blank=0`,
  `mdss` genpd active, DSI rails on, MDP 320 MHz / AXI 400 MHz /
  DSI VCO 450 MHz.  Manual `fb0/blank=4` cleanly suspended MDSS and
  stopped DSI clocks/rails (unblank restored them); thermal zones fell
  ~1–2 °C in ~72 s.
- Residual idle consumers: `venus0` GDSC forced on (`PWRSTS_ON`),
  `oxili` GDSC stays on with `oxilicx` off, a few MDSS AXI/AHB/vsync
  clocks remain on after blank, USB gadget/ULPI stays active while USB
  is attached, max17048 has no current/temp telemetry (and its
  power-supply status property reads garbage).
- Fix: mainline-only display blank/unblank on backlight off/on in
  `components/nexus5/bsp_nexus5.c` (`c7593bb`); 3.4 LED-class path is
  untouched.  The integrated mainline bare dev image boots with it.
  CPUfreq/OPP port remains the largest open power item (upstream Krait
  series unmerged; 3.4 `acpuclock-8974.c` is reference).

### Cleanup and diagnostics preservation

- Removed temporary diagnostics on `mainline-k1` (outer + kern);
  preserved on `mainline-k1-diag` branches and patch files in
  `android-nexus/docs/patches/`.

### Building bare images with either kernel

```sh
# 3.4 (default, unchanged)
bash scripts/build-image-bare.sh --dev
bash scripts/build-image-bare.sh --release

# mainline (separate output/publish name; dev only until RAM wipe exists)
bash scripts/build-image-bare.sh --dev --kernel mainline
bash scripts/build-all.sh --kernel mainline
```

- `scripts/build-kernel-mainline.sh` builds
  `../android-nexus/linux-7.3` (falling back to
  `../android-nexus/linux` for 6.16; override `KERNEL_MAINLINE_TREE`)
  using `components/linux/profiles/hammerhead-mainline.config` (7.3
  full config snapshot; `save-config` refreshes it; 6.16 snapshot kept
  at `hammerhead-mainline-6.16.config`) and writes
  `zImage+DTB = zImage-dtb`.
- `build-image-bare.sh --kernel mainline` uses separate
  `ko-mainline-bare` / `nexus5-bare-mainline` / `kern-nexus-bare-mainline`
  paths, passes `-DKERN_CAM_MAINLINE=ON`, overrides the boot cmdline to
  `console=ttyMSM0,115200n8 earlycon ...` (via `BOOT_CMDLINE` /
  `bootimg.py --cmdline`), and publishes
  `artifacts/kern-nexus-bare-mainline-dev.img` and
  `artifacts/kern-nexus-bare-mainline-release.img` without touching 3.4
  images.  Both variants carry the early-boot wipe; the release image
  is the recovery-installed no-shell/gated image, verified with a full
  recovery-flashed wipe cycle (see below).
- `gen_init_cpio.c` is taken from the selected kernel tree;
  `build-camd.sh` accepts `KERN_CAM_MAINLINE=1`.
- Integrated mainline bare dev image built and booted on-device:
  UART/earlycon, IMX179 + AT24 EEPROM probe, camd-ml streaming, no
  temporary diagnostic spam.
- Ownership split for the 7.3 port:
  `android-nexus/docs/k1-nexus-split.md`.


### Linux 7.3 bring-up and device test (2026‑12‑16)

- Branch `hammerhead/7.3` in `linux-7.3/` now has 25 commits on
  `v7.3.9`: the 13 K1 commits (hwrng/CAMSS/IMX179/DW9714/EEPROM/NFC/
  hammerhead DTS) plus the upstream MSM8974 IOMMU patch series
  (12 commits, head `3956ab8476ce`).
- 7.3 dropped no-IOMMU `drm/msm` support (`eab7766c79fd`,
  `c94fc6d35685`), so the first 7.3 boot failed DRM (`no IOMMU,
  bailing out`) and left fb0 missing.  Added the MSM8974 SMMU driver
  and DTS support from the "iommu: qcom_iommu: implement support for
  instances on MSM8974" series and enabled `CONFIG_QCOM_IOMMU=y`
  (+ selected `IOMMU_IO_PGTABLE_LPAE`, `ARM_DMA_USE_IOMMU`,
  `IOMMU_DEFAULT_DMA_STRICT`) in `hammerhead-mainline.config`.
  MDSS reset (`727f9d672d28`) was already in 7.3.9.
- Rebuilt integrated mainline bare dev image (kernel release
  `7.3.9-msm8974-00025-g3956ab8476ce`) and booted via `fastboot boot`:
  display/DRM initialised (`msm 1.13.0`, `fb0: msmdrmfb`), MDP IOMMU
  attached, bare fb0 ready, 1080x1920 screen-grab succeeded; camd-ml
  streamed binned 1640x1232.
- Device gates verified in serial shell:
  - `hwrng`: two distinct 8-byte reads (`56 e5 7b ce 56 9b 0b d9`,
    `5b 0e 06 6e 47 e7 cf 02`), `/dev/hwrng` present.
  - EEPROM: `at24 0-0050: 8192 byte 24c64`, nvmem first 32 bytes read
    (`07 02 1a 02 00 04 08 21 ...`).
  - NFC: `bcm2079x 5-0077: framed transport probed`, `/dev/bcm2079x`
    present; input: Synaptics PLG218 + gpio-keys probe, event1/2.
  - Camera: pushed `camtest` via UART XMODEM; `camtest static`
    (1640x1232, 8 frames) and `camtest staticfull` (3280x2464,
    STREAMON/STREAMOFF/STREAMON2 cycle, cycle2 frame) both rc=0.
- Known benign behaviour carried from 6.16: DW9714 CCI queue-0
  timeouts at probe/pre-stream and the suspend ramp (~50 writes at
  110 ms cadence), plus CCI timeouts during static lens focus writes.
  Idle camera child quiesces after ~30 s with no client, as designed.
  Physical touch/key interaction and UI Scan preview after wake remain
  operator checks.

- Operator confirmation on device (2026-12-16): power button, screen,
  screensaver, backlight off/on, NFC flow, and camera/UI preview all
  work on the 7.3 + IOMMU image.  Combined with the scripted gates
  above, the 7.3 port is ready for the next phase (RAM wipe).


### `CONFIG_INIT_ON_FREE_DEFAULT_ON` test (2026-12-16)

- Enabled in the 7.3 profile, rebuilt integrated dev image (build #4)
  and booted via `fastboot boot`.  Log confirms
  `mem auto-init: stack:off, heap alloc:off, heap free:on` plus the
  clearing notice; IOMMU/DRM/fb0, camera sensor/EEPROM, NFC, hwrng,
  shell and camd-ml streaming all work.
- Rough cost on this single-boot comparison: ~+0.3 s to fb0 ready/PID 1
  setup done, ~+0.5 s to camd-ml streaming line.
- Kept as complementary hardening only; second-boot bulk wipe still
  required for live pages.


### Early-boot RAM wipe port (2026-12-16)

- Added to `hammerhead/7.3` (head `30f2222ea755`):
  `arch/arm/mach-qcom/wipe.c`, `include/linux/qcom_wipe.h`, Kconfig
  `QCOM_RAM_WIPE`/`QCOM_RAM_WIPE_ON_POWEROFF`, calls from
  `mm_core_init()` and `kernel_init_freeable()`, `reboot()` poweroff
  interception, `/sys/kernel/wipe/arm`, hammerhead DTS `wipe-marker`
  reservation at `0x100f0000` and IMEM reboot-mode values.
- Config adds `SYSCON_REBOOT_MODE=y`, `QCOM_RAM_WIPE=y`,
  `QCOM_RAM_WIPE_ON_POWEROFF=y` (and keeps `INIT_ON_FREE_DEFAULT_ON=y`).
- Tests on device:
  - `wipe=test:64`: 64 MB wiped, continues boot.
  - `wipe=test`: 1875 MB wiped (free + CMA), continues boot.
  - Marker path: bare kern armed marker via sysfs; next boot (normal
    image, no `wipe=`) detected marker, wiped 1875 MB, cleared BCB,
    powered off via PS_HOLD.  Marker cleared (no wipe loop); USB
    reinsertion booted 3.4 charger mode; device now off.
- Still to exercise: `poweroff` syscall interception
  (`qcom_wipe_on_poweroff` -> `kernel_restart("recovery")`),
  `wipe=verify`, and a recovery-installed 7.3 release image flow.


### Wipe verify + poweroff intercept warm-reset fix (2026-12-16)

- New kernel head `88e46c8a64cc` on `hammerhead/7.3`:
  `qcom_wipe_on_poweroff()` sets `reboot_mode = REBOOT_WARM` before
  `kernel_restart("recovery")`.  Without this, ARM's default
  `REBOOT_HARD` made `pm8941-pwrkey` program PMIC PON for hard reset;
  the bootloader saw `reboot_by_key` and booted the normal partition
  instead of recovery even though `syscon-reboot-mode` wrote IMEM
  `0x77665502`.
- Device tests (via `fastboot boot`):
  - `wipe=verify`: 1875 MB wiped, `verification OK`, marker/BCB cleared,
    PS_HOLD poweroff.
  - `poweroff` intercept after fix: LK `Power on reason 20011` /
    `reboot_mode restart reason = recovery`; recovery partition 3.4
    wipe kernel found the marker, wiped 1499 MB, cleared BCB, powered
    off.  USB insertion re-powered into the 3.4 charger/Android boot.
- Clean image rebuilt/published from `88e46c8a64cc`:
  `artifacts/kern-nexus-bare-mainline-dev.img` sha256
  `c6202850159c4fa90817ef113232d24f8028762323a1bf6462be5e8dde8c66c0`
  (`7.3.9-msm8974-00027-g88e46c8a64cc`).
- Still pending (no-flash rule): recovery-installed 7.3 second boot and
  mainline `--release` enablement.


### Recovery-installed mainline wipe cycles and release image (2026-12-16)

- Owner authorized flashing `recovery` to finish validation.  Prior
  recovery partition backed up via TWRP root (`/dev/block/mmcblk0p20`)
  to `artifacts/recovery-3.4-backup.img` (22 MiB, sha256
  `0471e66579736d0e2b5f00ea925ff6b768b6074343a28e2164ec157e2e080f5c`).
  Boot partition untouched.
- Mainline dev image flashed to recovery:
  - LK loaded recovery mainline dev image (13,383,680-byte boot image),
    kernel `7.3.9-msm8974-00027-g88e46c8a64cc` #9;
  - bare shell `poweroff` -> LK `Power on reason 20010`,
    `reboot_mode restart reason = recovery`;
  - recovery partition mainline image loaded again:
    `wipe: poweroff marker found, wiping this boot`, mode 1,
    **1875 MB wiped**, BCB cleared, `wipe: powering off`, `reboot:
    Power down`; USB charger insertion re-powered 3.4 Android boot
    with marker cleared.
- Mainline `--release` enabled:
  - `scripts/build-image-bare.sh` no longer rejects
    `--release --kernel mainline`; it guards
    `CONFIG_QCOM_RAM_WIPE`, `CONFIG_QCOM_RAM_WIPE_ON_POWEROFF`,
    `CONFIG_SYSCON_REBOOT_MODE`; `scripts/build-all.sh --kernel
    mainline` now builds dev + release.
  - Built and published `artifacts/kern-nexus-bare-mainline-release.img`
    (13,144,064 bytes, sha256
    `f5ea05cf2ec6b5cc045b6019d127585aff95c80ff912de8a2dd721ad8a6da200`;
    kernel `7.3.9-msm8974-00027-g88e46c8a64cc` #9; cmdline
    `... kern_bare.persist=cache`, no shell, no autostart).
  - Flashed release image to recovery.  Owner held Vol+ through the 8 s
    gate to start kern, then tapped home power button and confirmed
    Yes.  UART:
    `wipe: marking RAM and restarting into recovery`; LK `Power on
    reason 20091`, `reboot_mode restart reason = recovery`; recovery
    loaded 13,142,016-byte boot image; Linux 7.3.9 #9; marker
    reservation logged;
    `wipe: poweroff marker found, wiping this boot`; mode 1;
    **1876 MB wiped**; `cleared bootloader control block` at 3.631 s;
    `wipe: powering off`; `reboot: Power down` at 3.652 s.
  - USB insertion re-powered into 3.4 Android charger boot; marker
    cleared, no wipe loop.  Device ended off; release image remains in
    recovery partition.
- Dev image artifact unchanged at sha256
  `c6202850159c4fa90817ef113232d24f8028762323a1bf6462be5e8dde8c66c0`.


### Mainline battery charging state fix (2026-12-16)

- Symptom: kern showed battery percentage but no charging indicator on
  the charger with 7.3.  Mainline sysfs showed `battery/status=Unknown`,
  `bq24190-charger/status=Full`, `charge_type=Fast`,
  `constant_charge_voltage=4208000`, `f_chrg_stat=3` at 96%.  3.4
  Android reported `ac/status=Charging` / `battery/status=Charging` and
  its DTS set `ti,vbat-max-mv=4352`, `ti,chg-current-ma=1600`,
  `ti,pre-chg-current-ma=256`, `ti,term-current-ma=128`,
  `ti,sys-vimin-mv=3500`.
- Kernel commits on `hammerhead/7.3`:
  - `e1e64996622a` `power: supply: max17040: set power supply fwnode
    for DT supplies` (`psy_cfg.fwnode = dev_fwnode(&client->dev)`).
  - `0e62f0353a44` `ARM: dts: qcom: msm8974-hammerhead: describe
    battery and charger limits` (`simple-battery`, `monitored-battery`
    on bq24192/max17048, `power-supplies = <&charger>`, charger
    `ti,system-minimum-microvolt = <3500000>`).
- Verified on mainline dev image: `bq24190-charger/status=Charging`,
  `charge_type=Fast`, `constant_charge_voltage=4352000`,
  `constant_charge_current=1600000`, `charge_term_current=128000`,
  `precharge_current=256000`, `f_chrg_stat=2`, `f_pg_stat=1`,
  `f_vreg=0x35`; `battery/status=Charging` (was `Unknown`), capacity
  95%, 4262500 uV.  kern's `BSP_PMIC_CHG_CHARGING` condition is met.
- Rebuilt/published clean images (`7.3.9-msm8974-00029-g0e62f0353a44`):
  - `artifacts/kern-nexus-bare-mainline-dev.img` sha256
    `656bd56df75454c43b6b5db3be8108ec0dc5074de7289af0dbeeac72907115f6`
  - `artifacts/kern-nexus-bare-mainline-release.img` sha256
    `3cceba7bd82fd48beaa70c787618ab594536198af79a91bf6e2aae0d0230f45c`,
    flashed to the recovery partition.
