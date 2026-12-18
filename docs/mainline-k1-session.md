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
added during bring‑up (camd/camd_v4l2/app_video + scanner/capture/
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
- Soft‑shoulder LUT in camd_v4l2 (exponential asymptote 240,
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
- camd_v4l2 STREAMON retry once after timeout; IMX179 driver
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
| AE/AF timing constants, LUT, saturation walk, AF raw metric, binned mode | camd/app_video/camd_v4l2 (`a3e6f8f`, `0b562fb`) | **No** — tuned for no‑ISP software pipeline at 3–13 fps; 3.4's ISP‑fed constants are correct there |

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
  UART/earlycon, IMX179 + AT24 EEPROM probe, camd streaming, no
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
  attached, bare fb0 ready, 1080x1920 screen-grab succeeded; camd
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
  shell and camd streaming all work.
- Rough cost on this single-boot comparison: ~+0.3 s to fb0 ready/PID 1
  setup done, ~+0.5 s to camd streaming line.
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


### Analyze Device vs image hashes + build fingerprint words (2026-12-16)

- Explained the mismatch: Analyze Device's `Recovery (logical)` /
  `Boot (logical)` rows are SHA-256(header page ‖ kernel bytes ‖
  ramdisk bytes), excluding boot-image page padding and partition tail;
  the published `.img` SHA-256 hashes the whole padded file.  Raw
  `aboot`/GPT/cache/misc rows are partition/block hashes, not image
  files.  On-device `verify` matched `408e488c...` for the flashed
  release image whose `.img` file SHA-256 was `3cceba7b...`.
- `/kern_manifest` (present in all bare images) has kernel-section
  SHA-256 (`zImage-dtb`) and running kern binary SHA-256 (`/init`) on
  mainline (2 tokens); 3.4 adds camera CPP firmware as a third token.
  It drives the running-source match; it is not a full-image manifest.
- UI (`kern` commit `73fa903`) moves the manifest block to a
  **Manifest (this ramdisk)** section near the top, adds a logical-hash
  note, and shows all three digest rows including **Manifest firmware**
  (previously parsed but not displayed).
- Build (`scripts/image-fingerprint.py`, wired into
  `scripts/make-boot-image.sh`) now prints for every packed image:
  file SHA-256, logical SHA-256 + 4 BIP39 words, kernel-section SHA-256
  + words, and all manifest tokens + words, matching Analyze Device's
  word derivation (`device_verify_words4()`).

Rebuilt/published images (kernel unchanged `7.3.9-msm8974-00029-g0e62f0353a44`):
- `artifacts/kern-nexus-bare-mainline-dev.img` sha256
  `221be77ee9ddbe240debf6f84b69fb469e806a8546ed6698ba777e98bdc69b93`;
  logical sha256 `d782c80fbe...`, words `fun flip discover summer`.
- `artifacts/kern-nexus-bare-mainline-release.img` sha256
  `003fc9c461d51876d4e1259c191eb1ceafd76ae1c9d155c272379442f3925dea`;
  logical sha256 `f3f8aef798c224e9af46f8a95cd21afb769a87795feff36d44aad25bfbbbccc5`,
  words `soup beyond taxi blue`; manifest kern words `piano noodle kind
  acquire`; firmware words `together what start safe`.  Flashed to the
  recovery partition.
- Device runtime `verify` on the new dev image read the flashed release
  recovery logical short id `f3f8aef7` and `manifest_present=1`,
  matching the build print.


### Mainline manifest drops CPP firmware; raw partition hash note (2026-12-16)

- Mainline camera is raw CAMSS/camd and has no downstream CPP, so
  mainline bare image builds no longer package
  `cpp_firmware_v1_2_0.fw` (or require the source file) and write only
  the kernel-section + kern-binary tokens to `/kern_manifest` (2 tokens).
  3.4 images continue to package the firmware and 3 tokens.  UI `kern`
  `5a9a712` shows the firmware row only when present and says "not
  packaged (mainline has no CPP firmware)" otherwise.
- Raw recovery-partition hash cannot be derived from the `.img` file:
  LK `fastboot flash recovery` writes only the image length into the
  0x1600000-byte partition and leaves the tail untouched.  Measured
  actual raw recovery `2538a5e2...` vs image+zero-tail `7c7bbf57...` and
  image+old-backup-tail `bd46ce7b...`; bytes at offset 0xc8a000 still
  held a previous dev image.  The logical hash (header page + kernel +
  ramdisk) is deterministic, printed by the build, and matches Analyze
  Device's Recovery (logical); a raw partition digest would require
  flashing a full-partition zero-padded image.
- Rebuilt/published mainline images (kernel unchanged
  `7.3.9-msm8974-00029-g0e62f0353a44`):
  - dev sha256 `fea1a39ec79276d0583519c762b24848224202e774cd197e8177d3ec582a3a90`;
    logical `7b1f9cf32c5516c491c038a9f8e98ba8f5f30bd948b8d6987786e10047b43b5b`,
    words `unaware vicious smile melt`; Manifest kern `31cf0e6a...`
    words `shrimp tide prefer alley`.
  - release sha256 `e9d42b1f18995c7540553be88e2f40efc94bef3b741cb31ba043d8edf4c2e753`;
    logical `71842fc81967821781fde1143819bcce7b7d3ae74d727fd6851139c858791997`,
    words `ship magnet call coconut`; Manifest kern `79b4c8c6...`
    words `traffic october bracket cousin`; flashed to recovery.
  - Device runtime `verify` confirmed recovery logical id `71842fc8`,
    `manifest_present=1`, no `/lib/firmware/cpp_firmware` in ramdisk.


### Single camd name + manifest removal (2026-12-16)

- Unified the camera daemon identity: `camd_ml.c/.h` renamed to
  `camd_v4l2.c/.h` (functions `camd_v4l2_*`), mainline uses the same
  `camd` binary/name as 3.4 (no separate `camd-ml` output in
  `build-camd.sh`; logs now `[camd] streaming ...`).  The mainline V4L2
  transport is still compiled into the `camd` binary; 3.4 transport
  remains in `camd.c`.
- Dropped `/kern_manifest` and all manifest component hashes:
  - `build-image-bare.sh` and `build-recovery-ramdisk.sh` no longer
    generate/package it; mainline still omits CPP firmware, 3.4 keeps
    `cpp_firmware_v1_2_0.fw` for its camera path.
  - `device_verify.h/.c` no longer parses manifest tokens, scans
    boot/recovery kernel sections or computes running-source; global
    fingerprint inputs are unchanged (domain v4: aboot, boot/recovery
    logical, kern files, lock).  Device Fingerprint still matches.
  - Analyze Device page shows only Device Fingerprint, Bootloader, GPT,
    Recovery logical, Boot logical, Cache raw, Misc/BCB, Kern files
    (manifest/running-firmware sections removed).  `bare_init.c` shell
    `verify` output simplified accordingly.
  - `scripts/image-fingerprint.py` now prints only file SHA-256, layout,
    logical SHA-256 and 4 BIP39 words.  `image-fingerprint.py` no longer
    reads ramdisks.
- Rebuilt/reflashed mainline images (kernel unchanged `00029-g0e62f0353a44`):
  - dev sha256 `fbbf4882c16621e011a33257f128bd39869b982d68d3d4b22a4392e202d2e520`;
    logical `0c1a3ded75d98202c64b778c05799b7e22357d4a52fb42afe7acf9e84a681863`,
    words `corn element remind robot`.
  - release sha256 `655c4540e5235b054b9babb9faf2c73e53d2027846b9e8321c20420f0d1f4040`;
    logical `66054b6f8035811b8c1e45a5d1faa3c0d9d8e9c4cb3f62778a62b718c1cf0324`,
    words `object practice safe allow`; flashed to recovery.
  - Runtime dev image verification: `verify rc=0 ok=1 kern_files=4
    unlocked=1`, recovery short id `66054b6f`, no `/kern_manifest` node,
    `[camd] streaming 1640x1232 ...`.


### Analyze Device: drop cache/misc raw hashes, show boot reason (2026-12-16)

- Removed raw `Cache (raw)` and `Misc / BCB` partition hashing and rows
  from `device_verify`/Analyze Device:
  - `dev_verify` now hashes only aboot, GPT, logical boot/recovery,
    `/data/kern` files and the lock byte; `Cache` was 259 MiB of ext4
    metadata/journal churn (changes on every mount, no stable compare
    value); its user-state files are covered by `kern_files_sha`.
    `Misc` is replaced by **Boot reason** parsed from `/proc/cmdline`
    (`androidboot.bootreason=` preferred, else `bootreason=`).
  - Removed the long Boot/Recovery logical explanation; recovery row is
    now labelled `Recovery (logical, not .img)`.
  - Shell `verify` prints `boot_reason=...`; `device_verify.h` drops
    `cache_sha`/`misc_sha` and adds `boot_reason[64]`.
- Verified on device dev image: `verify rc=0 ok=1 kern_files=4
  unlocked=1 boot_reason=fastboot`, recovery short id `0c012091`.
- Rebuilt/published mainline images (kernel unchanged
  `7.3.9-msm8974-00029-g0e62f0353a44`):
  - dev sha256 `740626c26ed3326fc98c857774754abe14ba3444d21367bb35b623c21cf961a5`;
    logical `0df0422cae742fecb41922bb8b6688f5162373d0707e9dc248c5ef07524f4b7b`,
    words `daughter analyst razor soldier`.
  - release sha256 `5992b668acc6e2f0d121dc5e3261618c4efecf832cac7a4367c690b60f4ddacc`;
    logical `0c012091ffdc42af17d5fe53e1bc82ed7249341f491bf756f14a52e3c5072401`,
    words `copy catch elevator wine`; flashed to recovery.


### Boot row label, boot-reason/misc findings, Android boot.img fingerprint (2026-12-16)

- `Boot (logical)` row also labelled `Boot (logical, not .img)`.
- Checked bootloader/misc signalling:
  - `misc` first 2048 bytes is the Android BCB (cleared by bare_init on
    every boot) and offset 0x4000 is LGE devinfo magic `ANDROID-BOOT!`
    with lock flags at +0x10; no booted-partition field.
  - 3.4 `lge/devices_lge.c` only parses cmdline `bootreason=` into
    ram_console `Boot info: Last boot reason` and `androidboot.mode=`
    into LGE boot mode (normal/charger/factory); it has no partition
    identifier.  LK's signal is the cmdline `bootreason=`/restart reason
    (`recovery`, `fastboot`, `reboot_by_key`, `wdog_bark`, ...), which
    is what Analyze Device displays as `Boot reason`.
- `scripts/image-fingerprint.py` works on the Android `boot.img` too
  (tested on Android `ANDROID!` boot images); compare its logical words
  with `Boot (logical, not .img)` for added boot-partition verification
  against a known ROM image.  Docs updated.


Final rebuild with both logical labels `(not .img)` and Android
boot.img fingerprint note (2026-12-16, kernel unchanged `00029`):
- dev sha256 `d6de5e6a17e8d4d72218fa9923ec5956cfdec7920eb55a6c5ec370f3e323f0d0`;
  logical `01e00d89424a2274de75dae037447be33669fe93daa39a2358ba4dcd50bf9815`,
  words `always accuse celery enable`; Manifest removed, no CPP firmware.
- release sha256 `ddf6226f95e18919f4670908bd4797cb0b4235bd1b4e0e4dcec14786e64e80de`;
  logical `c82a017fe0c8f11eb493445e66656f939864022285ad6aad3113dcbe78271a60`,
  words `camera dizzy zebra boil`; flashed to recovery.
- Runtime dev verify: `verify rc=0 ok=1 kern_files=4 unlocked=1
  boot_reason=fastboot`, recovery short id `c82a017f`; camera
  `[camd] streaming 1640x1232`.


### Preserve BCB request before clear + boot heuristic (2026-12-16)

- `bare_init` now snapshots the first 2048 bytes of `misc` to
  `/tmp/kern/bcb.bin` before `bare_handle_bcb_wipe()`/`bare_clear_bcb()`
  (logs `bcb snapshot: 2048 bytes saved before clear`).
- `device_verify` reads the snapshot (fallback misc for TWRP contexts),
  normalises the 32-byte BCB command field, detects `--wipe_data` /
  `--wipe_cache` in the first 832 bytes, and derives a boot hint:
  `fastboot` (cmdline fastboot or BCB bootloader), `recovery` (cmdline
  recovery or BCB boot-recovery/recovery/wipe tokens), `boot` (other
  cmdline bootreason), else `unknown`.
- Analyze Device now shows `Boot reason`, `BCB request`, `Boot hint`;
  shell `verify` prints the same fields.
- Device test on `adb reboot bootloader` → `fastboot boot` dev image:
  - snapshot `/tmp/kern/bcb.bin` first bytes `bootloader ...`
  - after bare clear, misc page is zero (`bcb cleared on misc partition`)
  - `verify rc=0 ok=1 kern_files=4 unlocked=1`, `boot_reason
    fastboot`, `bcb_request bootloader`, `boot_hint fastboot`,
    recovery short id `9220ff6d`, `[camd] streaming`.
- Rebuilt/published images (kernel unchanged `00029-g0e62f0353a44`):
  - dev sha256 `ad5cbac85fae8641b34111c9ef393ac7f061e69d26ee4b71c2c7ab5ee0450453`;
    logical `2431aa56c11dc736e0b8cbcb5ec09686acd3519c9d215d87591ebce76590a6cf`,
    words `move crystal force casual`.
  - release sha256 `a73d92eceedc9b81ad60b3fbf9f092abdcb7d5858d82062d8c05f7a21aa5684c`;
    logical `9220ff6d600c095f256a3dfd941c6567a23125b43ad6927ebcd082efc38f47b5`,
    words `embrace cable remain account`; flashed to recovery.
