# K1 split: kern-nexus vs android-nexus (7.3 handoff)

As of 2026-12-16 the mainline K1 port is split along a deliberate
ownership line so the userspace/BSP work stays with kern while the
kernel tree and board patches remain in `android-nexus` for the next
kernel port (7.3).

## 1. Goes to `kern-nexus`

Branch `mainline-k1` (outer repo + `kern` submodule):

* **Runtime / BSP** (`components/nexus5/`): mainline kernel fallbacks
  (ttyMSM0, input by name, backlight class path, battery/charger
  fallbacks, `FBIOPAN_DISPLAY` commit path), bare-init PID1, ACM
  configfs fallback, serial shell fixes, in-process camera bridge.
  New: mainline display blank/unblank on backlight off/on.
* **Camera userspace** (`components/camera/`): `camd_ml.c` V4L2
  transport, IMX179/DW9714 mainline backend, 1080×1080 binned
  demosaic fast path, mainline AE/AF adaptations (time-based settle,
  extended actuator range, squared gradient metric, scene-generation
  refocus trigger).
* **kern submodule** (`mainline-k1`): native scanner/capture preview
  path, geometry adapt, AE-lock refocus gate, camera pipeline hooks.
* **Build integration**:
  * `scripts/build-kernel-mainline.sh` — builds the external mainline
    tree (default `../android-nexus/linux`, override
    `KERNEL_MAINLINE_TREE`) into `zImage+DTB = zImage-dtb`.
  * `components/linux/profiles/hammerhead-mainline.config` — full
    config snapshot (source of truth; refresh with
    `scripts/build-kernel-mainline.sh save-config`).
  * `scripts/build-image-bare.sh --dev --kernel mainline` (or
    `KERN_KERNEL=mainline`) — builds the mainline bare dev image with
    `KERN_CAM_MAINLINE=ON`, mainline cmdline (`ttyMSM0` + earlycon),
    separate build/output paths and publishes
    `artifacts/kern-nexus-bare-mainline-dev.img`; never overwrites the
    3.4 published images.  `--release` is rejected until the
    recovery-installed mainline release/wipe flow is validated (7.3
    dev has the early-boot wipe/marker support).
  * `scripts/build-all.sh --kernel mainline` — builds the mainline
    bare dev image instead of the 3.4 dev+release pair.
  * `scripts/bootimg.py` / `scripts/make-boot-image.sh` — optional
    `--cmdline` / `BOOT_CMDLINE` override.
  * `scripts/build-camd.sh` accepts `KERN_CAM_MAINLINE=1` as well as
    `CAMD_MAINLINE=1`.
* **Diagnostics archive**: branch `mainline-k1-diag` in outer repo
  (`c7593bb`) and kern submodule (`5f188c8`), plus patch exports in
  `android-nexus/docs/patches/mainline-k1-diagnostics-{kern-nexus,kern}.patch`.
  The working `mainline-k1` branches are clean of temporary `diagk`,
  frame-dump and high-frequency trace additions.

## 2. Remains in `android-nexus` for the 7.3 port

* **Kernel tree and patches**: `linux/` on branch `hammerhead/6.16`
  (base stable v6.16.12), currently head `81e7f98f96b2`.  Contains
  hammerhead DTS, MSM8974 CAMSS/CCI support, IMX179 sensor driver,
  DW9714 binding/use, camera-power regulator + AT24C64 EEPROM node,
  NFC BCM2079x transport, qcom-rng `hwrng`, computed 323.2 MHz
  `link_freq`, etc.  These are the commits to rebase/carry onto 7.3.
* **New 7.3 worktree**: `linux-7.3/` on branch `hammerhead/7.3`
  (created from stable v7.3.9; separate from `linux/`; currently
  `3956ab8476ce` with the MSM8974 qcom_iommu patch series applied and
  `CONFIG_QCOM_IOMMU=y`; see `docs/linux-7.3-progress.md`).
* **Kernel-only helper and evidence**: `scripts/build-mainline-kernel.sh`
  (defaults to the kern-nexus config snapshot, falls back to local
  `msm8974-kern.config`), `scripts/camtest.c`, `docs/k1-progress.md`,
  `docs/patches/`, and `build/` test images.  `msm8974-kern.config`
  remains as a fallback copy; the source of truth is now
  `kern-nexus/components/linux/profiles/hammerhead-mainline.config`.
* **Deferred / port-to-7.3 work**:
  * CPU frequency scaling: 6.16 has no active cpufreq driver/OPP; the
    upstream `qcom-cpufreq-nvmem` krait support needs krait-cc/HFPLL
    nodes/data and CPU/L2 OPP tables (3.4 `acpuclock-8974.c` is the
    reference).  Idle load is ~0.3 % with cores in `cpu-spc`; not yet
    fixed.
  * Residual idle power after display blanking: `venus0` GDSC is
    `PWRSTS_ON`; `oxili` parent GDSC stays on with child `oxilicx` off;
    a few MDSS AXI/AHB/vsync clocks remain enabled; USB/ULPI gadget
    stays on while USB is attached; max17048 gives no current/temp.
  * Mainline RAM wipe: early-boot wipe + `wipe=test`/`verify`/marker
    poweroff path ported on `hammerhead/7.3` (`30f2222ea755` +
    `88e46c8a64cc`), with warm-reset poweroff intercept (`Power on
    reason 20091`/`reboot_mode restart reason = recovery`).  Full
    recovery-flashed cycles verified for both dev and release images:
    mainline recovery image found marker, wiped 1875/1876 MB, cleared
    BCB, powered off; release image
    `artifacts/kern-nexus-bare-mainline-release.img` is installed in
    the recovery partition (prior 3.4 recovery backed up at
    `artifacts/recovery-3.4-backup.img`).  `build-image-bare.sh
    --release --kernel mainline` and `build-all.sh --kernel mainline`
    now build the release image; Android boot partition untouched.
  * Mainline battery/charging: hammerhead DTS now has a
    `simple-battery` (4.352 V max / 1.6 A charge, 256 mA precharge,
    128 mA term, 3.5 V sys-min) wired to bq24192 and max17048, and
    max17040 passes its fwnode so `power-supplies = <&charger>` works.
    Verified on 7.3: `bq24190-charger/status=Charging`,
    `f_chrg_stat=2`, `constant_charge_voltage=4352000`,
    `battery/status=Charging`; kern's charge indicator path is restored.
    Commits `e1e64996622a` + `0e62f0353a44` (`00029` images).
  * Optional OIS driver for the identified OnSemi LC898111A.
  * Front camera (MT9M114B), GPU, Android 17 / LineageOS 24 port.

## 3. Build commands

```sh
# 3.4 (existing path, unchanged; published images untouched)
bash scripts/build-image-bare.sh --dev
bash scripts/build-image-bare.sh --release

# mainline 6.16 dev image (kernel tree default ../android-nexus/linux)
bash scripts/build-image-bare.sh --dev --kernel mainline
# or a 7.3 worktree once ported:
KERNEL_MAINLINE_TREE=../android-nexus/linux-7.3 \
    bash scripts/build-image-bare.sh --dev --kernel mainline
```
