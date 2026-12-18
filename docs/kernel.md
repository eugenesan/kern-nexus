# Kernel and memory wipe

## 1. The kernel tree

`kern-nexus` uses the same hammerhead 3.4 CAF kernel as `krux-nexus`:

* fork: `eugenesan/android_kernel_lge_hammerhead`
* working branch: `airgap-cam-wipe`
* head: `airgap-cam-wipe` topic commits on `origin/lineage-23.2` (`59eb6b5`)
  — exact current/backup tips and rollback commands: `status.md` §8
* base for the patch series: `lineage-23.2`
* source: the shared `../linux` tree (`KERNEL_TREE`), branch
  `airgap-cam-wipe` on `origin/lineage-23.2` (five topic commits:
  camera, wipe, usb, board, config); defconfig/profiles in
  `components/linux/`.  There is no in-tree `linux/` submodule.

The same shared tree also carries the 6.16 and 7.3 hammerhead kernels
on branches `qcom-msm8974-6.16.y-wipe` and
`qcom-msm8974-7.3.y-wipe` (7.3 is the main working/default kernel).
They build with `scripts/build-kernel-modern.sh` from the tracked
full-config snapshots `components/linux/profiles/msm8974-kern-7.3.config`
/ `msm8974-kern-6.16.config`; their power-off wipe is the
`QCOM_RAM_WIPE` mechanism (marker at `0x100f0000`, recovery reboot,
early-boot wipe, power off before userspace) rather than the 3.4
`MEMORY_WIPE` design below, with the same user-visible flow.  The
rest of this document describes the 3.4 kernel; see `build.md` §2 for
kernel selection and `components/linux/README.md` for the profiles.

The patch series includes:

* **camera/CPP/ISP**: `cf9fd9c` (keep a written buffer two frames),
  `93cca96` (CPP points at the buffer the ISP just wrote), `04893de`
  (return the ISP buffer), `0cd4362` (CPP `-ENODATA` on empty event queue),
  `bc0ddf0` (mask CAMIF IRQ for y-only), `916fb72` (y-only VFE completion);
* **CPP firmware loader**: `95f4b0f` (read the firmware from
  `/lib/firmware` directly);
* **USB gadget/adb**: `drivers/usb/gadget/android.c` and `f_fs.c` changes
  from the same branch;
* **memory wipe**: `wipe.c`, `sys.c`, `mm/init.c`, `init/main.c`,
  Kconfig/Makefile, `MEMORY_WIPE_ON_POWEROFF`;
* **panic restart**: `fdfae872` (restart on panic rather than power off);
* **hammerhead board**: volume-key `qcom,master-en` in
  `msm8974-hammerhead.dtsi` only — `msm-pm8941.dtsi` stays upstream (the
  earlier full vendor import duplicated the hammerhead pin values and was
  reverted; see `archive/REVIEW-2026-12-06.md` §C);
* **defconfig/profile**.

KernelSU commits are **excluded**: kern-nexus runs as root from the
ramdisk and does not need KernelSU.  If a future feature needs it, import it
as a separate opt-in patch set.

## 2. Build configuration

`lineageos_hammerhead_defconfig` plus `components/linux/profiles/hammerhead.list`
and `hammerhead-keep.list`:

* `CONFIG_KERNEL_GZIP=y` — gzip kernel (the hammerhead bootloader
  cannot take XZ); `CONFIG_RD_GZIP=y`, `CONFIG_KEXEC` off;
* `CONFIG_MEMORY_WIPE=y`;
* `CONFIG_MEMORY_WIPE_ON_POWEROFF=y`;
* `CONFIG_NFC_BCM2079X=y`;
* camera/CPP/ISP options from `hammerhead-keep.list` (camera section);
* `CONFIG_DEVTMPFS=n` — TWRP's ueventd creates `/dev`, including the
  runtime camera nodes.  Do not toggle the tracked profile for a
  diagnostic build; use `KEEPLISTS=` (see `components/linux/README.md`).
  Bare builds are the exception that proves the rule: they pass a
  generated copy of the keep-list with that line flipped to
  `CONFIG_DEVTMPFS=y`, so PID1 can mount devtmpfs itself; the tracked
  profile stays `=n`.

Use `zImage-dtb`.  `zImage` has no appended DTB and the bootloader refuses
it.

## 3. The power-off wipe

### 3.1 Marker

The LGE persistent-RAM region is 1 MiB at `meminfo.bank[1].start + 1 MiB`;
the ram console used only the first 256 KiB.  The spare tail is preserved
across a warm reset and is RAM only:

```
KRUX/KERN marker physical: 0x100F0000
magic: 0x4b525857 ("KRXW")

struct kern_wipe_marker {
    u32 magic;
    u32 magic_inv;
    u32 seq;
    u32 crc;        /* CRC32 of the fields above */
};
```

`CONFIG_ANDROID_PERSISTENT_RAM=y` must stay even if the ram console is
turned off: it reserves the region.  The ram console itself is optional.

### 3.2 Flow

1. `sys_reboot(LINUX_REBOOT_CMD_POWER_OFF)` is intercepted (`kernel/sys.c`)
   unless this boot is already the wipe boot.
2. `kern_wipe_reboot()` writes the marker and calls
   `kernel_restart("recovery")`.
3. `msm_restart_prepare("recovery")` writes IMEM `0x77665502`; the
   bootloader boots the recovery partition (the same mechanism as
   `reboot recovery`).
4. At `mem_init()` (`arch/arm/mm/init.c` → `wipe_main()`), the marker is
   valid → `WIPE_MODE_ALL`, `wipe_from_marker = 1`.
5. The engine zeros free lowmem pages (bootmem bitmap) and unreserved
   highmem pages (`memblock` + `kmap_atomic_pfn`), then flushes caches.
6. `kernel_init()` calls `wipe_poweroff()` after the PMIC/restart drivers
   initialise; it clears the marker and zeroes the bootloader control
   block (first 2048 bytes of the misc partition, via the block layer —
   otherwise a stale `boot-recovery` BCB re-enters recovery on the next
   boot), prints `wipe: powering off`, and powers off through the normal
   PMIC path.  The direct PSHOLD write is only a fallback.
7. The marker is cleared only at that final power-off, so a crash during
   the boot re-wipes.

**Armed when kern starts (dead man's switch).**  Independently of
the power-off path above, userspace arms the marker via
`/sys/kernel/wipe/arm` *only when kern actually starts*: in bare
boots after the Vol+ gate passes (a gate timeout never arms), in
TWRP context at kern start.  `arm_memblock_init()` reserves the
marker page (`wipe_reserve_marker()`, independent of
`CONFIG_ANDROID_RAM_CONSOLE`'s persistent-RAM reservation).  So any
reset after kern started that bypasses the `POWER_OFF` syscall —
`RESTART`/`RESTART2`, panic, watchdog, physical power-button —
leaves the marker set, and the next kern-kernel boot wipes RAM at
`mem_init()` before userspace.  The clean path is unchanged:
`POWER_OFF` still converts to a wipe reboot in `sys.c`, and the
wipe boot clears the marker in `wipe_poweroff()`.  (Arming on every
kernel boot — linux `591ebb8` — caused spurious wipes after
gate-timeout boots and a wipe/reboot loop; fixed by arming from
userspace + writing the TLMM PS_HOLD register on MSM8974, linux
`39a848f`.  The dev no-wipe kernel build disables the whole
feature, see §6.)

No NAND, no BCB, no userspace, no kexec, no second kernel.

### 3.3 Limits

* The wipe covers **free pages only**.  Reserved memory — framebuffer,
  scanout, ION/camera carveouts — is not wiped.
* The current kernel wipe does not scrub the display/ION carveouts.  Leave
  that as a separate hardening feature; it is not required for the wipe.
* If the recovery boot does not happen, the marker is gone with RAM and the
  wipe is not retried; the secrets are gone too.
* A charger can power the phone back on.  If the boot partition's Android
  is broken (`/system/bin/init` missing), the phone bootloops in Android:
  this is not the wipe.  Enter the bootloader (Volume Down + Power), select
  Recovery, or repair Android.

## 4. `k_run`, `k_next` and build flags

The kernel wipe is self-contained; there is no userspace wipe protocol to
implement.  In this document:

* **`k_run`** is the live boot.  Its only wipe responsibility is the normal
  shutdown path (`reboot(LINUX_REBOOT_CMD_POWER_OFF)`), which the kernel
  intercepts and turns into the marker/recovery boot.  The marker is
  also armed at every boot (§3.2), so an unexpected reset wipes on the
  next kern boot instead of preserving RAM contents.
* **`k_next`** is the next boot: `mem_init()` sees the marker, wipes free
  pages, and powers off before userspace.

Use the build flags for development instead of a separate wipe binary:

* `KERN_RELEASE=0` — development logs/features;
* `KERN_SEAL=0` — dev image with adb;
* the delivered image uses `KERN_RELEASE=1`, `KERN_SEAL=1`.

The kernel does not wipe reserved memory (framebuffer, ION/camera
carveouts).  If the threat model requires it, add a display/camera scrub to
the shutdown path as a separate feature; it is not part of the current
kernel wipe.

**Current gap (2026-11-15):** the userspace half of that is not done in
the port.  There is no `secure_memzero()` in `components/nfc`,
`components/seedkeeper`, `components/camera` or `ports/`: PINs, SeedKeeper
session keys and ECDH material, camera frames and the framebuffer are not
scrubbed before power-off.  This is a release gate; see
[status.md](status.md) §2 and §7.

## 5. Kernel build

```sh
bash scripts/build-kernel.sh
# -> /tmp/kern-nexus/ko/arch/arm/boot/zImage-dtb
```

The script requires the shared `../linux` tree checked out on branch
`airgap-cam-wipe` (`git -C ../linux switch airgap-cam-wipe`); it
validates the branch/tip and refuses tracked modifications
(`scripts/kernel-common.sh`, `KERNEL_ALLOW_DIRTY=1` overrides).
`KERNEL_OUT` selects another output directory.  The output must be
on disk, not `/tmp` (tmpfs).  For 6.16/7.3 use
`scripts/build-kernel-modern.sh --kernel 6.16|7.3` instead (output
`$KERN_NEXUS_BUILD/ko-<kind>/...`), with the shared tree switched to
`qcom-msm8974-<kind>.y-wipe`.

The kernel and ramdisk are packed by `scripts/build-image-recovery.sh` using the
TWRP template.  The image is gzip.

## 6. Verification

* **Development builds:** `scripts/build-kernel.sh --no-wipe` (or
  `KERN_WIPE=0`) turns off both `CONFIG_MEMORY_WIPE` and
  `CONFIG_MEMORY_WIPE_ON_POWEROFF` through
  `components/linux/profiles/hammerhead-dev-nowipe.list`.  The script fails if
  the resulting `.config` still enables either symbol.  Use this while
  iterating; a second boot followed by a power-off is the release wipe,
  not a crash.  Release builds keep the default (`--wipe`).
* `scripts/build-kernel.sh` prints the final config; check
  `CONFIG_MEMORY_WIPE_ON_POWEROFF=y`, `CONFIG_NFC_BCM2079X=y`,
  `CONFIG_KERNEL_GZIP=y`, `# CONFIG_KEXEC is not set`, and the radios off.
* Boot a dev image and run `dmesg | grep wipe`; a `wipe=test` image
  wipes ~1488 MB and continues.
* The real test: use kern's Shutdown (or `reboot -p`), watch the serial
  trace for `wipe: marking RAM`, `restart reason = recovery`,
  `wipe: poweroff marker found`, `wipe: N MB wiped`, `wipe: powering off`.
* After the successful wipe the marker is cleared; the next normal boot
  must not re-wipe.
