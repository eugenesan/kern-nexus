# Linux 7.3 hammerhead K1 port — progress log

Worktree: `/home/user/Develop/src/android-nexus/linux-7.3`
Branch: `hammerhead/7.3`, based on tag `v7.3.9`
(`d88db0afbbce4f1e9d73fcd16ec4ed872b6a5bc5`, "Linux 7.3.9").
The 6.16 worktree `/home/user/Develop/src/android-nexus/linux`
(`hammerhead/6.16` @ `81e7f98f96b2`) was left untouched and clean.
Build directory: `/tmp/opencode/k1-ko73` (out-of-tree, cross
`arm-linux-gnueabihf-gcc 15.2.0`, ccache).

## Carried from hammerhead/6.16

| Commit | Area | Notes |
|---|---|---|
| `e702da32a9dd` | `hwrng: qcom` | Adapted to 7.3: driver moved to `drivers/char/hw_random/qcom-rng.c`, `crypto_rng` interface + `qcom_rng_enable()` dropped upstream. Re-added LFSR/HW-enable programming in the hwrng `init` callback (guarded by new `needs_enable` match flag) and set `hwrng_support=true` + `needs_enable=true` for `qcom,prng` (MSM8974). Clock is enabled by the hwrng core init/cleanup now present in 7.3. |
| `d1ea980a34fd` | `media: camss` | Added `CAMSS_8x74` enum, 8974 CSIPHY/CSID/ISPIF/VFE resource tables (3 CSIPHY, 4 CSID, 4-line ISPIF, 2 VFE), `msm8974_resources`, `qcom,msm8974-camss` match, and ISPIF allocation in probe. Adapted to 7.3 `camss_subdev_resources`: regulators are `struct regulator_bulk_data` with `.supply`/`.init_load_uA`, clocks are name-looked-up and 8974 DT clock names (`top_ahb`, `iface`, `bus`, …) were kept (the extra 8x16 `ahb`/`vfe_ahb`/`vfe_axi` clocks do not exist on 8974); `link_entities` callback is gone from `struct camss_resources`. |
| `3f7955a7144a` | `media: camss` | Treat `CAMSS_8x74` like 8x16 for CSID src-pad code, CSIPHY clk-mux, VFE src-pad code, and ISPIF 8x16 formats; 4 ISPIF lines and 8x96 ISPIF IRQ handler as on 6.16. |
| `28e571cfcb22` | `media: camss` | Drop `IOMMU_DMA` dependency and switch VFE capture buffers from `VIDEOBUF2_DMA_SG` to `VIDEOBUF2_DMA_CONTIG` (no MSM8974 IOMMU; SG buffers came out offset). |
| `937a3b9daaaa` | dt-bindings | `qcom,msm8974-camss.yaml` binding carried verbatim from 6.16. |
| `cb7111c595a4` | ARM DTS | `qcom-msm8974.dtsi`: CAMSS node (`fda00000`, 3 CSIPHY / 4 CSID / ISPIF / 2 VFE, clocks, IRQs, `CAMSS_VFE_GDSC`). |
| `04d966c33702` | ARM DTS | `qcom-msm8974.dtsi`: CCI references `CAMSS_VFE_GDSC` power domain. |
| `864bbfd18a1c` | `media: i2c` | Sony IMX179 driver + `sony,imx179-cam-power` regulator driver (shared module power for sensor/EEPROM), 323.2 MHz PLL-derived link frequency, exposure/gain group-hold, CCI write retries. File identical to 6.16 head; compiled cleanly on 7.3 (see build section). |
| `f3c5b7e04607` | NFC | `drivers/nfc/bcm2079x.c` framed transport (`/dev/bcm2079x`, downstream `_IO(0xFA, …)` ABI), Kconfig/Makefile outside NFC core menu. File identical to 6.16 head. |
| `c39d149dac77` | ARM DTS | Hammerhead BCM2079x node on `blsp2_i2c5` @ `0x77`, IRQ TLMM 59, ven/wake TLMM 94/92. |
| `fc32e2857e54` | ARM DTS | Hammerhead volume-key PMIC pin `input-enable`. |
| `c0ef7c5cf8b5` | ARM DTS | Hammerhead GPU explicitly disabled for fbdev-only kern boot. |
| `57334f83b230` | ARM DTS | Hammerhead CAMSS/CCI enabled; IMX179 @ CCI0 0x10 on csiphy0 (lanes 0 2 3 4, clock lane 1, 323.2 MHz), DW9714 @ 0x0c, AT24C64 EEPROM @ 0x50 (read-only, 32-byte pages), `camera-power` node with MCLK0 + rails/GPIOs, `pm8941_lvs2` and `mclk0_pin_a`. |

## Conflicts / 7.3 API changes found

- **qcom-rng** moved from `drivers/crypto/qcom-rng.c` to
  `drivers/char/hw_random/qcom-rng.c`; 7.3 removed the `crypto_rng`
  interface and the `qcom_rng_enable()` helper. Kconfig symbol is now
  `CONFIG_HW_RANDOM_QCOM` (old `CONFIG_CRYPTO_DEV_QCOM_RNG` is gone).
  Without the driver change `qcom,prng` returns early from probe with
  `hwrng_support=false` and never registers `/dev/hwrng`.
- **CAMSS** gained many SoCs since 6.16 and changed resource tables:
  `regulators` entries are now `struct regulator_bulk_data` (not
  strings), clocks are looked up by DT name and 8x16/8x39 tables list
  extra `ahb`/`vfe_ahb`/`vfe_axi` clocks not present in the 8974 DT,
  and `camss_resources.link_entities` was removed. The `CAMSS_8x74`
  resource tables were rebased onto the 7.3 struct layout and the
  `camss_probe()` ISPIF-allocation condition updated.
- **CAMSS video streaming PM**: 7.3 moved `v4l2_pipeline_pm_get()`
  from `.open` to vb2 `.prepare_streaming()`/`.unprepare_streaming()`
  (before `start_streaming`), so the 6.16 commit adding an explicit
  `pm_runtime_resume_and_get(camss->dev)` inside `video_start_streaming`
  was not carried. The pipeline `s_power` walk should now power CAMSS
  before sensor `s_stream`; **verify on device** (if CCI times out at
  STREAMON, re-add the runtime-PM get/put pair as in 6.16 commit
  `94f3e1d1`).
- **DW9714**: 7.3 upstream gained `powerdown` GPIO support and
  regulator power-up/down in probe/runtime PM (plus 12–14 ms power-up
  delay). No 6.16-specific DW9714 driver patch existed; the carried DT
  node (`vcc-supply = <&pm8941_l17>`, no powerdown GPIO) is unchanged.
  Watch for extra regulator/runtime-PM chatter from the VCM at probe.
- **Upstream DTS drift**: 7.3 already has hammerhead `model = "LG Nexus 5"`,
  `mmc0` alias, `wifi@1` label, and removed `pm8841_s2`/`s4` + remote
  proc `cx-supply`; these 6.16 differences were not re-applied. `wifi@1`
  (7.3) kept instead of the 6.16 branch's `bcrmf@1` rename.
- **IMX179 / BCM2079x** source files required no edits for 7.3 (same
  media/i2c/gpiod APIs).

## Config refresh

- Seeded `/tmp/opencode/k1-ko73/.config` from the 6.16 full config
  snapshot `kern-nexus/components/linux/profiles/hammerhead-mainline.config`
  (not overwritten), ran `make olddefconfig` for 7.3.9.
- Enabled/checked for K1:
  `CONFIG_HW_RANDOM=y`, `CONFIG_HW_RANDOM_QCOM=y`,
  `CONFIG_VIDEO_CAMERA_SENSOR=y`, `CONFIG_VIDEO_QCOM_CAMSS=y`,
  `CONFIG_VIDEO_IMX179=y`, `CONFIG_VIDEO_DW9714=y`,
  `CONFIG_EEPROM_AT24=y`, `CONFIG_NFC_BCM2079X=y`.
  (`CONFIG_CRYPTO_DEV_QCOM_RNG=y` in the 6.16 snapshot is gone in 7.3.)
- `VIDEOBUF2_DMA_CONTIG=y` is selected by the patched CAMSS Kconfig.
- Refreshed full 7.3 config copy for handoff:
  `/home/user/Develop/src/android-nexus/msm8974-kern-7.3.config`
  (new file; the 6.16 kern-nexus snapshot and `msm8974-kern.config`
  were not modified).  It can seed the kern-nexus 7.3 profile when
  that repo is updated.

## Build result

**Success** (clean build, exit 0). Built out-of-tree in
`/tmp/opencode/k1-ko73` with:

```sh
cd linux-7.3
ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- \
CC="ccache arm-linux-gnueabihf-gcc" HOSTCC="ccache gcc" \
    make O=/tmp/opencode/k1-ko73 -j4 zImage dtbs
```

- Kernel release: `7.3.9-msm8974-00013-g57334f83b230`
- Build log: `/tmp/opencode/k1-ko73-build.log` (0 errors; no
  compiler diagnostics from the ported drivers).
- Artifacts:
  - zImage: `/tmp/opencode/k1-ko73/arch/arm/boot/zImage`
    (9,302,152 bytes)
  - hammerhead DTB:
    `/tmp/opencode/k1-ko73/arch/arm/boot/dts/qcom/qcom-msm8974-lge-nexus5-hammerhead.dtb`
    (53,828 bytes)
  - combined kernel+DTB:
    `/tmp/opencode/k1-ko73/arch/arm/boot/zImage-dtb`
    (9,355,980 bytes, `cat zImage DTB`)
- Verified compiled as built-ins: `drivers/char/hw_random/qcom-rng.o`,
  `drivers/media/i2c/imx179.o`, `drivers/media/platform/qcom/camss/*.o`,
  `drivers/nfc/bcm2079x.o`; hammerhead DTB compiled without dtc errors.
- `.config` in `/tmp/opencode/k1-ko73/.config` is identical to
  `/home/user/Develop/src/android-nexus/msm8974-kern-7.3.config`.
- **Note:** `/tmp` reached ~90 % (821 MiB free) after the build;
  `vmlinux.unstripped` was removed to reclaim ~294 MB (~1.1 GiB free
  now).  Keep build artifacts/space in mind before running more
  parallel builds.

## Boot caveats / handoff

- **Use the refreshed 7.3 config:**
  `KERNEL_MAINLINE_CONFIG=/home/user/Develop/src/android-nexus/msm8974-kern-7.3.config`
  (or copy it into the kern-nexus 7.3 profile later).  Seeding 7.3
  from the old 6.16 snapshot without refresh leaves
  `CONFIG_HW_RANDOM_QCOM` unset (old `CRYPTO_DEV_QCOM_RNG` is gone),
  so `/dev/hwrng` will be absent.
- **Kernel+DTB packaging:** config has `CONFIG_ARM_APPENDED_DTB=y`;
  concatenate zImage + hammerhead DTB (`zImage-dtb` above) into the
  boot-img template, matching `build-kernel-mainline.sh` /
  `build-mainline-kernel.sh`.  No boot image was created or flashed
  here; device work is left to the main session (fastboot boot only).
- **Boot cmdline (same as existing mainline 6.16 images):**
  `console=ttyMSM0,115200n8 earlycon androidboot.hardware=hammerhead loop.max_part=7 loglevel=7`
  plus kern bare extras (`kern_bare.persist=cache`, optionally
  `kern_bare.autostart=1`).
- **First-boot watch items:**
  1. CAMSS PM at STREAMON: 7.3 uses vb2
     `prepare_streaming`/`v4l2_pipeline_pm_get` (not the 6.16
     video_open path).  If sensor/DW9714 CCI writes time out at stream
     start, re-add the explicit `pm_runtime_resume_and_get/put` around
     `video_start_streaming`/`stop_streaming` from 6.16 `94f3e1d1`.
  2. DW9714: 7.3 driver adds optional `powerdown` GPIO and
     `regulator_enable/disable` in probe/runtime PM (12–14 ms power-up
     delay).  Hammerhead node has no powerdown GPIO; `vcc` is
     `pm8941_l17` (also camera avdd, shared via `cam_power`).
  3. `/dev/hwrng` read should return data and `/dev/bcm2079x` should
     exist; EEPROM sysfs/nvmem reads and camera probe/stream/QR need
     on-device re-verification.
- `qcom,msm8974-camss.yaml` was carried verbatim from the RFC; run
  `make dt_binding_check` later if upstream submission is considered.
- Mentioned in `docs/k1-nexus-split.md` as deferred (not ported here):
  Krait CPUfreq/OPP, residual display blank clocks, OIS driver, front
  camera, RAM wipe.

## Next steps

1. Main session: package a boot image from the 7.3 `zImage-dtb`
   using `KERNEL_MAINLINE_TREE=../android-nexus/linux-7.3` with the
   refreshed config, then fastboot-boot and run the existing K1 gates
   (serial, display/touch/keys, hwrng, NFC, IMX179 probe + stream,
   EEPROM, DW9714 AF).
2. Kernel config folded into
   `kern-nexus/components/linux/profiles/hammerhead-mainline.config`
   (7.3) on the main session; the previous 6.16 snapshot is preserved as
   `hammerhead-mainline-6.16.config` (and `msm8974-kern-6.16.config`).
   Build scripts now default to `../android-nexus/linux-7.3`.  Keep
   `linux-7.3/ hammerhead/7.3` as the kernel branch (25 commits on top
   of `v7.3.9`, do not push until instructed).
3. If CAMSS STREAMON/CCI issues appear, port the 6.16 explicit CAMSS
   runtime-PM get/put in `start_streaming` and check DW9714 runtime-PM
   behavior.  Add `arch/arm/configs/msm8974_defconfig` refresh only if
   the fallback defconfig workflow is needed (6.16 had one, but K1
   build uses the full profile snapshot).


## Bring-up result (2026-12-16)

First 7.3 boot showed the expected DRM blocker: 7.3 removed no-IOMMU
`drm/msm` support, so `msm_kms_init_vm()` returned `-ENODEV`
(`no IOMMU, bailing out`) and left `/dev/fb0` missing.  Applied the
12-patch upstream series **"iommu: qcom_iommu: implement support for
instances on MSM8974"** (Dmitry Baryshkov, patchew
`20260809-msm8974-iommu-upstream-v1-0-87f5cd492560`) on
`hammerhead/7.3`; it applied cleanly, head is now `3956ab8476ce`
(25 commits on `v7.3.9`).  MDSS reset (`727f9d672d28`) was already
in 7.3.9.  Enabled `CONFIG_QCOM_IOMMU=y` in the 7.3 config
(olddefconfig also selects `IOMMU_IO_PGTABLE_LPAE`, `ARM_DMA_USE_IOMMU`,
`IOMMU_DEFAULT_DMA_STRICT`, `IOMMU_API`, `OF_IOMMU`).

Rebuilt the integrated kern-nexus bare dev image with the 7.3 tree and
booted via `fastboot boot`:

- Kernel release `7.3.9-msm8974-00025-g3956ab8476ce`; build #3.
- MDP IOMMU attached (`platform fd900100.display-controller: Adding to
  iommu group 0`); DRM initialised `msm 1.13.0`, `fb0: msmdrmfb frame
  buffer device`; bare init found fb0 and `screen-grab.py` read the
  1080x1920 page successfully.
- `camd-ml` printed `streaming 1640x1232 stride=2056`; idle child
  quiesced after ~30 s with no client (expected).
- Pushed `camtest` over UART XMODEM and verified:
  - `camtest static` (binned 1640x1232): STREAMON ok, 8 frames saved,
    rc=0.
  - `camtest staticfull` (3280x2464): STREAMON ok, 8 frames saved,
    STREAMOFF + STREAMON2 ok, cycle2 frame captured, rc=0.
- Serial shell checks: `/dev/hwrng` two distinct 8-byte reads
  (`56 e5 7b ce 56 9b 0b d9`, `5b 0e 06 6e 47 e7 cf 02`);
  `/dev/bcm2079x` present (`bcm2079x framed transport probed`);
  `/dev/input/event1/2` (Synaptics PLG218 + gpio-keys) present;
  EEPROM nvmem first 32 bytes `07 02 1a 02 00 04 08 21 ff ff ff ff
  56 61 6c 77 82 8c 93 99 9b 98 93 8b 82 77 6c 61 56 5e 6a 76`.
- Known carried behaviour: DW9714 CCI queue-0 timeouts at probe and
  suspend ramp (same as 6.16; ~110 ms cadence, bounded); static lens
  focus writes also showed CCI timeouts.  UI touch/key interaction and
  the Scan camera preview after wake still need an operator check.
- klog/test log: `/tmp/opencode/k1/uart-73-iommu.log`.

### Operator confirmation (2026-12-16)

On-device operator check passed on the 7.3 + qcom_iommu image: power
button, screen, screensaver, backlight off/on, NFC flow, and camera/UI
preview all work.  This closes the 7.3 bring-up gate; next phase is
RAM wipe on the 7.3 tree.


## `CONFIG_INIT_ON_FREE_DEFAULT_ON` test (2026-12-16)

Enabled `CONFIG_INIT_ON_FREE_DEFAULT_ON=y` in the 7.3 profile, rebuilt
(integrated bare dev image, build #4) and booted via `fastboot boot`:

- Boot log confirms `mem auto-init: stack:off, heap alloc:off, heap
  free:on` and `mem auto-init: clearing system memory may take some
  time...`.
- Boot succeeded normally: IOMMU/DRM/fb0, IMX179 + AT24 EEPROM, NFC,
  hwrng, bare shell and camd-ml streaming (1640x1232) all came up.
- Rough timing comparison against the previous 7.3 boot (single sample):
  bare fb0 ready ~3.13 s -> ~3.44 s, PID 1 setup done ~3.28 s -> ~3.60 s,
  camd-ml streaming line ~4.74 s -> ~5.21 s (roughly +0.3 s to PID 1,
  ~+0.5 s to streaming).
- This is complementary hardening only: live kernel/PID1 pages are not
  freed, so the second-boot bulk wipe is still required.


## Early-boot RAM wipe port (2026-12-16)

Ported the airgap second-boot RAM wipe to `hammerhead/7.3`; new head
`30f2222ea755` (26 commits over `v7.3.9`).

Kernel changes:
- `arch/arm/mach-qcom/wipe.c` + `include/linux/qcom_wipe.h`, Kconfig
  `QCOM_RAM_WIPE` and `QCOM_RAM_WIPE_ON_POWEROFF`.
- Hook in `mm/mm_init.c` (`qcom_wipe_early()` before
  `memblock_free_all()`) wipes free lowmem/highmem pages via
  `for_each_free_mem_range()` plus all CMA areas; firmware no-map
  regions are skipped.  Modes `wipe=1|test[:MB]|verify|info` and
  marker detection (`KRXW` magic/CRC at `0x100f0000`).
- Hook in `init/main.c` after `do_basic_setup()` calls
  `qcom_wipe_poweroff()`: clears marker and misc-partition BCB, then
  powers off (with TLMM PS_HOLD fallback).
- Hook in `kernel/reboot.c` intercepts
  `LINUX_REBOOT_CMD_POWER_OFF` to write the marker and
  `kernel_restart("recovery")`; `/sys/kernel/wipe/arm` exposes
  userspace arming.
- Hammerhead DTS reserves `0x100f0000..0x100f0fff` as `wipe-marker`
  (mapped, non-no-map) and adds IMEM reboot-mode values
  normal/bootloader/recovery; config enables `SYSCON_REBOOT_MODE=y`,
  `QCOM_RAM_WIPE=y`, `QCOM_RAM_WIPE_ON_POWEROFF=y` (plus previously
  enabled `INIT_ON_FREE_DEFAULT_ON=y`).

Device tests (integrated bare dev image, build #5 on the pre-commit
tree; final image rebuilt from commit `30f2222ea755` as
`7.3.9-msm8974-00026-g30f2222ea755`):
- `wipe=test:64`: reserved marker logged
  (`0x100f0000..0x100f0fff map non-reusable`), `wipe: start (mode 2,
  test 64 MB)`, `wipe: 64 MB wiped`, `test complete, continuing boot`;
  full display/IOMMU/camera/NFC/EEPROM boot fine.
- `wipe=test` (no limit): `wipe: 1875 MB wiped` (free ranges + 256 MiB
  CMA), continues boot normally.
- Marker/poweroff path: bare kern arms `/sys/kernel/wipe/arm`
  (`wipe: marker armed (userspace)`); after reboot through Android and
  `fastboot boot` of the same wipe kernel without `wipe=`, boot logged
  `poweroff marker found, wiping this boot`, `1875 MB wiped`,
  `cleared bootloader control block`, `powering off`, `reboot: Power
  down`; poweroff worked via PS_HOLD (bootloader next reported
  `Power-off reason: Triggered from PS_HOLD`).  USB charger insertion
  powered the phone back into the 3.4 charger boot; marker was cleared
  (no wipe loop).  Device ended powered off/no USB (needs power key to
  resume).
- Not yet exercised: `qcom_wipe_on_poweroff` (the `poweroff` syscall
  intercept -> `kernel_restart("recovery")`), `wipe=verify`, and the
  recovery-partition-installed 7.3 release flow (no flashing).


## Wipe verify + `poweroff` intercept validation (2026-12-16)

Follow-up head `88e46c8a64cc` (27 commits over `v7.3.9`) adds the warm
reset fix needed for the `poweroff` syscall interception path.

Tests via `fastboot boot` of a dev image built from `30f2222ea755`:
- `wipe=verify`: `wipe: start (mode 1, test 0 MB, verify 1)`,
  `wipe: 1875 MB wiped`, `wipe: verification OK`; marker and BCB cleared
  and device powered off via PS_HOLD.
- `poweroff` from the bare shell (syscall interception):
  - `qcom_wipe_on_poweroff()` wrote the marker and `syscon-reboot-mode`
    wrote `0x77665502` to IMEM offset `0x65c`, as confirmed by a
    temporary diagnostic readback.
  - **Bug found:** ARM defaults `reboot_mode` to `REBOOT_HARD`; the
    `pm8941-pwrkey` reboot notifier therefore programmed the PMIC PON
    for hard reset instead of warm reset.  The bootloader reported
    `Power on reason 11` / `reboot_mode restart reason = reboot_by_key`
    and booted the normal boot partition (Android), leaving the marker
    pending.
  - **Fix (`88e46c8a64cc`):** `qcom_wipe_on_poweroff()` now sets
    `reboot_mode = REBOOT_WARM` before `kernel_restart("recovery")`,
    matching 3.4's explicit `PON_POWER_OFF_WARM_RESET`.  Temporary
    diagnostics in `msm-poweroff.c`/`syscon-reboot-mode.c` were
    reverted.
- Re-test with the fix (dirty build #8 before commit, identical source
  to `88e46c8a64cc`):
  - `wipe: marking RAM and restarting into recovery`
  - bootloader: `Power on reason 20011`,
    `reboot_mode restart reason = recovery`
  - recovery partition kernel (3.4 wipe-capable image) logged
    `wipe: poweroff marker found, wiping this boot`, `wipe: start (mode
    1, test 0 MB, verify 0)`, `wipe: 1499 MB wiped`,
    `wipe: cleared bootloader control block`, `wipe: powering off`
  - `reboot: Power down` / PS_HOLD poweroff; USB insertion re-powered
    the phone into the 3.4 charger/Android boot (marker already
    cleared, no wipe loop).
- Remaining limitation: without flashing partitions (owner rule), the
  second boot can only run the recovery partition's existing 3.4 wipe
  kernel rather than a recovery-installed 7.3 image; the 7.3
  marker-detection path itself was already validated earlier via
  `fastboot boot`.  Mainline `--release` remains rejected until the
  recovery-installed 7.3 flow is validated.

Published mainline dev image rebuilt from clean `88e46c8a64cc`:
`artifacts/kern-nexus-bare-mainline-dev.img`, sha256
`c6202850159c4fa90817ef113232d24f8028762323a1bf6462be5e8dde8c66c0`
(kernel `7.3.9-msm8974-00027-g88e46c8a64cc`).


## Recovery-installed mainline wipe cycle + release image verified (2026-12-16)

Owner authorized flashing the recovery partition for final validation.
Before flashing, the previous recovery partition was dumped via TWRP
root (`adb shell cat /dev/block/mmcblk0p20`) to
`kern-nexus/artifacts/recovery-3.4-backup.img` (22 MiB,
sha256 `0471e66579736d0e2b5f00ea925ff6b768b6074343a28e2164ec157e2e080f5c`,
matching the live partition).  Boot partition was never flashed.

- **Mainline dev image in recovery** (clean `88e46c8a64cc`, dev image
  sha256 `c6202850...`, expected 13,385,728 bytes):
  - LK loaded the recovery partition image (13,383,680-byte boot image),
    cmdline included `kern_bare.autostart=1`; kernel 7.3.9 ... #9 came
    up and armed the marker via kern userspace.
  - Bare-shell `poweroff` -> `wipe: marking RAM and restarting into
    recovery` -> LK `Power on reason 20010`,
    `reboot_mode restart reason = recovery`.
  - LK loaded the recovery partition **mainline** image again; kernel
    logged `wipe: poweroff marker found, wiping this boot`,
    `wipe: start (mode 1, test 0 MB, verify 0)`, **`wipe: 1875 MB
    wiped`**, `wipe: cleared bootloader control block`, `wipe: powering
    off`, `reboot: Power down`.
  - USB insertion re-powered into the 3.4 Android boot with marker
    cleared (no wipe loop).
- **Mainline `--release` enabled and verified**:
  - Removed the mainline `--release` rejection in
    `scripts/build-image-bare.sh`, added a release config guard for
    `CONFIG_QCOM_RAM_WIPE`, `CONFIG_QCOM_RAM_WIPE_ON_POWEROFF` and
    `CONFIG_SYSCON_REBOOT_MODE`, and updated `scripts/build-all.sh`
    (`--kernel mainline` now builds dev + release).
  - Built `boot-kern-bare-mainline-release.img` (13,144,064 bytes, kernel
    `7.3.9-msm8974-00027-g88e46c8a64cc` #9; cmdline
    `... kern_bare.persist=cache`, no shell, no autostart, Vol+ gate
    active), sha256
    `f5ea05cf2ec6b5cc045b6019d127585aff95c80ff912de8a2dd721ad8a6da200`.
    Flashed to recovery partition.
  - Booted recovery; owner held Vol+ during the 8 s gate to start kern,
    then tapped the home-screen power button and confirmed Yes.
  - UART:
    - `wipe: marking RAM and restarting into recovery`
    - LK `Power on reason 20091`,
      `reboot_mode restart reason = recovery`
    - LK loaded 13,142,016-byte recovery boot image; Linux
      `7.3.9-msm8974-00027-g88e46c8a64cc` #9;
      cmdline `... kern_bare.persist=cache`; marker reservation
      `0x100f0000..0x100f0fff map non-reusable wipe-marker@100f0000`
    - `wipe: poweroff marker found, wiping this boot`,
      `wipe: start (mode 1, test 0 MB, verify 0)`, **`wipe: 1876 MB
      wiped`**, `wipe: cleared bootloader control block` (3.631 s),
      `wipe: powering off`, `reboot: Power down` (3.652 s).
  - USB insertion re-powered into the 3.4 Android charger boot; marker
    cleared, no loop.  Device ended off.
  - Published `kern-nexus-bare-mainline-release.img` sha256
    `f5ea05cf2ec6b5cc045b6019d127585aff95c80ff912de8a2dd721ad8a6da200`.
    Dev image remains `kern-nexus-bare-mainline-dev.img` sha256
    `c6202850159c4fa90817ef113232d24f8028762323a1bf6462be5e8dde8c66c0`.
- Current device state: mainline release image is installed in the
  recovery partition; Android boot partition untouched; phone off.


## Battery charging state / bq24192 + max17048 fix (2026-12-16)

Symptom reported on the new mainline kernel: kern showed the battery
level but no charging indicator on the charger.

Live mainline 7.3 sysfs (USB attached) before the fix:
- `battery`: capacity 96%, voltage_now 4285000, **status=Unknown**
- `bq24190-charger`: **status=Full**, charge_type=Fast, online=1,
  constant_charge_voltage=4208000, input_current_limit=500000,
  `f_chrg_stat=3` (charge termination done), `f_pg_stat=1`,
  `f_vbus_stat=1`, `f_vreg=0x2c`.

3.4 Android at the same battery state reported:
- `ac/status=Charging`, `charge_type=Fast`, `battery/status=Charging`
  (capacity 98%).
- The 3.4 hammerhead DTS configured the charger:
  `ti,vbat-max-mv = <4352>`, `ti,chg-current-ma = <1600>`,
  `ti,pre-chg-current-ma = <256>`, `ti,term-current-ma = <128>`,
  `ti,sys-vimin-mv = <3500>`.

Two root causes:
1. Mainline `bq24190_charger` had no `monitored-battery` limits, so it
   left the charger at its 4.208 V default and terminated early at ~96%
   (`Full`).  kern's battery indicator only appends the charge symbol for
   `BSP_PMIC_CHG_CHARGING`, so `Full` means no charging indicator.
2. `max17040_battery` registered its power supply without a fwnode, so
   the DT `power-supplies` link from `max17048@36` to `bq24192@6b` was
   ignored and `battery/status` read `Unknown` (kern's BSP fallback was
   masking this by reading `bq24190-charger/status`).

Kernel fixes on `hammerhead/7.3`:
- `e1e64996622a` `power: supply: max17040: set power supply fwnode for
  DT supplies` — set `psy_cfg.fwnode = dev_fwnode(&client->dev)`.
- `0e62f0353a44` `ARM: dts: qcom: msm8974-hammerhead: describe battery
  and charger limits` — add `simple-battery` node (4.352 V max charge,
  1.6 A charge, 256 mA precharge, 128 mA termination, 3.2/4.352 V design
  range); charger gets `monitored-battery` +
  `ti,system-minimum-microvolt = <3500000>`; fuel gauge gets
  `power-supplies = <&charger>` + `monitored-battery`.

Verified on mainline dev image with the new DTB/driver:
- `bq24190-charger/status=Charging`, `charge_type=Fast`, online=1,
  `constant_charge_voltage=4352000`, `constant_charge_current=1600000`,
  `charge_term_current=128000`, `precharge_current=256000`,
  `f_chrg_stat=2`, `f_pg_stat=1`, `f_vreg=0x35` (no early Full).
- `battery/status=Charging` (via supplier; was `Unknown`), capacity 95%,
  voltage_now 4262500 — matches kern's `BSP_PMIC_CHG_CHARGING` path.

Rebuilt clean images (`7.3.9-msm8974-00029-g0e62f0353a44`):
- published `kern-nexus-bare-mainline-dev.img` sha256
  `656bd56df75454c43b6b5db3be8108ec0dc5074de7289af0dbeeac72907115f6`
- published `kern-nexus-bare-mainline-release.img` sha256
  `3cceba7bd82fd48beaa70c787618ab594536198af79a91bf6e2aae0d0230f45c`
  and flashed to the recovery partition (new release image installed).


## Image fingerprint build print + Analyze Device manifest visibility (2026-12-16)

- Clarified Analyze Device hashes: `Recovery (logical)`/`Boot (logical)`
  are SHA-256(header page || kernel || ramdisk) without page padding,
  so they do not equal the `.img` file SHA-256; raw aboot/GPT/cache/misc
  rows are partition/block digests.  On-device `verify` matched the
  flashed release logical hash (`f3f8aef7...` for new release,
  previously `408e488c...` for file `3cceba7b...`).
- `/kern_manifest` contains 3 digests: kernel section (`zImage-dtb`),
  running kern executable and camera CPP firmware.  App UI was showing
  manifest rows only at the very bottom (kernel/kern; firmware was
  parsed but never shown); `kern` submodule commit `73fa903` moves a
  **Manifest (this ramdisk)** section near the top, shows kernel, kern
  and firmware rows, and adds a logical-hash definition note.
- `scripts/image-fingerprint.py` (called from `make-boot-image.sh`) now
  prints build-time file SHA-256, logical SHA-256 + 4 BIP39 words,
  kernel-section SHA-256 + words, and manifest tokens + words; words
  match `device_verify_words4()`.
- New published images (kernel unchanged `00029-g0e62f0353a44`):
  dev sha256 `221be77ee9ddbe240debf6f84b69fb469e806a8546ed6698ba777e98bdc69b93`
  (logical `d782c80f...`, words `fun flip discover summer`), release
  sha256 `003fc9c461d51876d4e1259c191eb1ceafd76ae1c9d155c272379442f3925dea`
  (logical `f3f8aef7...`, words `soup beyond taxi blue`); new release
  flashed to recovery partition.  Runtime `verify` on the dev image
  confirmed recovery short id `f3f8aef7` and `manifest_present=1`.


## Mainline manifest excludes CPP firmware; raw partition hash note (2026-12-16)

- Mainline camera uses raw CAMSS/camd-ml (no CPP): mainline bare image
  build (`build-image-bare.sh --kernel mainline`) now omits
  `cpp_firmware_v1_2_0.fw` and writes a 2-token `/kern_manifest` (kernel
  section + kern binary); 3.4 keeps the firmware and 3-token manifest.
  UI `kern` `5a9a712` hides the firmware row / states not packaged for
  mainline.
- Raw recovery partition SHA-256 cannot be computed from the `.img`:
  fastboot writes only image length, leaving stale tail bytes in the
  0x1600000-byte partition (measured raw `2538a5e2...` vs image+zeros
  `7c7bbf57...` and image+backup-tail `bd46ce7b...`).  The logical hash
  (header page + kernel + ramdisk) is deterministic, printed by the
  build, and matches Analyze Device Recovery (logical).
- Rebuilt/published images (kernel unchanged `00029-g0e62f0353a44`):
  dev sha256 `fea1a39e...` logical `7b1f9cf3...` words `unaware vicious
  smile melt`; release sha256 `e9d42b1f...` logical `71842fc8...` words
  `ship magnet call coconut`; release flashed to recovery.  Runtime
  verify on dev image matched `71842fc8`, `manifest_present=1`.


## Single camd name + manifest removal (2026-12-16)

- Renamed mainline transport `camd_ml.c/.h` -> `camd_v4l2.c/.h`
  (`camd_v4l2_*`), logs `[camd]`, build-camd always outputs `camd`;
  mainline and 3.4 use the same `camd` daemon/binary.
- Dropped `/kern_manifest` generation and all manifest component hashes
  from images; `device_verify` no longer parses manifest/running-source
  and Analyze Device shows only Device Fingerprint + raw/logical
  partition hashes + Kern files.  `image-fingerprint.py` prints file
  SHA-256, layout, logical SHA-256 and 4 BIP39 words only.
- Rebuilt images: dev sha256 `fbbf4882...` logical `0c1a3ded...` words
  `corn element remind robot`; release sha256 `655c4540...` logical
  `66054b6f...` words `object practice safe allow`; new release flashed
  to recovery.  Runtime verify: recovery `66054b6f`, no `/kern_manifest`,
  camera `[camd] streaming 1640x1232`.


## Analyze Device cleanup: no cache/misc hashes, boot reason (2026-12-16)

- Dropped raw cache (259 MiB volatile ext4 metadata/journal, redundant
  with kern-files hash) and misc/BCB hashing from Analyze Device; boot
  reason now parsed from `/proc/cmdline` (`androidboot.bootreason=` or
  `bootreason=`).  Recovery row labelled `Recovery (logical, not .img)`;
  long Boot/Recovery logical note removed.  Shell verify prints
  `boot_reason=fastboot`.
- Rebuilt images (kernel unchanged 00029): dev sha256 `740626c2...`
  logical `0df0422c...` words `daughter analyst razor soldier`;
  release sha256 `5992b668...` logical `0c012091...` words `copy catch
  elevator wine`; release flashed recovery; runtime verify matched
  recovery `0c012091`, boot_reason=fastboot.


## Boot label + boot reason/misc findings (2026-12-16)

- Both logical rows now labelled `(logical, not .img)`.
- `misc`: first 2048 bytes Android BCB (bare_init clears it), offset
  0x4000 LGE devinfo `ANDROID-BOOT!` + lock flags; no booted-partition
  field.  3.4 `lge/devices_lge.c` parses only cmdline `bootreason=`
  (ram_console Boot info) and `androidboot.mode=`; LK signals boot path
  via `bootreason=` (`recovery`, `fastboot`, `reboot_by_key`, ...),
  shown as Analyze Device Boot reason.
- `scripts/image-fingerprint.py` also fingerprints Android `boot.img`
  (`ANDROID!` header) -> logical words compare with `Boot (logical, not
  .img)`; recommended for checking the boot partition against a known
  ROM image (trusted check still RAM-booted image).


### Final Boot-label rebuild (2026-12-16)

- dev sha256 `d6de5e6a...` logical `01e00d89...` words `always accuse
  celery enable`; release sha256 `ddf6226f...` logical `c82a017f...`
  words `camera dizzy zebra boil`; release flashed recovery; dev verify
  `boot_reason=fastboot`, recovery `c82a017f`, `[camd] streaming`.


## BCB snapshot + boot hint heuristic (2026-12-16)

- `bare_init.c` snapshots misc first 2048 bytes to `/tmp/kern/bcb.bin`
  before clearing; `device_verify` parses command + wipe tokens and
  combines with cmdline bootreason for Boot hint (`fastboot`/`recovery`/
  `boot`/`unknown`). Analyze Device + shell verify show BCB request/hint.
- Device fastboot-boot test: snapshot `bootloader`; after clear misc
  zero; verify `boot_reason fastboot`, `bcb_request bootloader`,
  `boot_hint fastboot`, recovery `9220ff6d`.
- New images (kernel 00029): dev sha256 `ad5cbac8...` logical
  `2431aa56...` words `move crystal force casual`; release sha256
  `a73d92ee...` logical `9220ff6d...` words `embrace cable remain
  account`; release flashed recovery.
