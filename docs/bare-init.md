# Bare-init experiment: kern as PID 1 (no TWRP, no userspace)

**Status:** merged to `master` 2026-12-07 (pre-merge stable tips kept
as `master-20261207` in outer/kern, `airgap-cam-wipe-20261207` in
linux).  Shipped builds are unaffected (everything bare is behind
`KERN_BARE_INIT=ON`; see "Dual-variant builds" in Results).

## Idea

Today kern runs inside TWRP's ramdisk: TWRP init is PID 1, ueventd
creates device nodes, services mount `/data`, and our init stub picks
kern vs TWRP.  The bare experiment deletes all of that: the boot image
is the experiment kernel plus a minimal initramfs whose `/init` **is**
the kern binary (built with `KERN_CAMERA_IN_PROCESS=ON`, so camd is
inside the same binary as a fork+exec `--camd` child).  Kern-as-PID1:

1. mounts `proc`, `sysfs`, `devtmpfs` on `/proc`, `/sys`, `/dev` with
   plain `mount(2)` syscalls from its own code — there are no userspace
   tools to do it with, and none are needed (`mount` is a syscall, the
   `/bin/mount` tools are just frontends; the TWRP-context init stub
   already mounts userdata the same way);
2. creates `/dev/graphics/fb0 -> /dev/fb0` (the BSP hard-codes the
   ueventd path; devtmpfs provides `/dev/fb0`);
3. installs auto-reaping (`SIGCHLD` → `SIG_IGN`) — PID 1 inherits every
   orphan and must not accumulate zombies, and must never exit (that
   panics the kernel);
4. **forks the serial shell child now**, while still single-threaded —
   forking the multi-threaded LVGL process later would be unsafe;
5. continues into the normal `app_main()` UI loop.

Every setup step logs to `/dev/kmsg` (→ serial console), so a hang is
visible on serial with the exact stage.

The initramfs rootfs is writable ramfs, so kern's existing
`mkdir /data/kern/...` in `prepare_tmpfs_paths()` works unmodified —
settings simply persist only until reboot.  Mounting a real partition
(userdata `mmcblk0p28`, or cache `mmcblk0p27`) from PID 1 is a later
milestone; the init stub already mounts userdata ext4 by syscall, so
the mechanism is proven.

## Firmware

Only one file is needed: the CPP firmware
(`components/camera/fw/cpp_firmware_v1_2_0.fw`), embedded in the
initramfs at `/lib/firmware/cpp_firmware_v1_2_0.fw` where the kernel's
`request_firmware` looks; camd's same-inode guard makes its staging
copy a no-op there.  NFC needs nothing: the BCM2079x driver requests no
firmware (chip firmware is already present; `.ncd` blobs are
recovery-only).

## Serial shell (POC)

A native command loop in the forked child on `/dev/ttyHSL0`
(commands: `help`, `version`, `status`, `ls [path]`,
`reboot [bootloader|recovery|android]`, `poweroff`).  `reboot` uses
`LINUX_REBOOT_CMD_RESTART2` — the MSM restart driver maps
`"bootloader"`/`"recovery"` strings, so the shell can return the phone
to fastboot for the next `fastboot boot` cycle.  `exit` is refused on
purpose.  A static busybox/toybox shell (compiled for armhf, embedded
or as a file in the initramfs) may replace this later; the POC stays
single-binary.

## Kernel / image notes

- `CONFIG_DEVTMPFS=y` via the documented diagnostic pattern: a
  temporary copy of `hammerhead-keep.list` with its `CONFIG_DEVTMPFS=n`
  line removed, plus `hammerhead-exp-bare.list` forcing it on
  (`scripts/build-image-bare.sh`; tracked profiles keep `=n` — TWRP's
  ueventd provides nodes in the shipped image).
- Built `--no-wipe`: reboot-heavy test loops must not take the
  power-off wipe path.
- Boot image reuses the TWRP template header verbatim (load
  addresses, page size, cmdline — which already carries
  `console=ttyHSL0,115200,n8`).
- **Boot with `fastboot boot` only.  Never flash** this image to
  `boot` or `recovery` during the experiment.
- Vol+ kern-start gating (like the init stub: Vol+ → kern, otherwise
  reboot to Android) is a **later milestone**, kept in the design only.
  The bare image always starts kern directly for now.

## Build / boot

Development image (serial shell + busybox, no-wipe kernel, verbose
camd optional):

```sh
bash scripts/build-image-bare.sh --dev
# -> artifacts/kern-nexus-bare-dev.img (and $KERN_NEXUS_BUILD/boot-kern-bare.img)
fastboot boot artifacts/kern-nexus-bare-dev.img
# serial (ttyUSB0, 115200 8N1): kern-nexus bare: … logs, then bare-sh>
```

Release image (no shell at all — the `KERN_BARE_SHELL=OFF` build has
no shell process forked and accepts no serial input; busybox is not
embedded; wipe-enabled kernel, release-silent camd, gate active):

```sh
bash scripts/build-image-bare.sh --release
fastboot flash recovery artifacts/kern-nexus-bare-release.img   # when installing
```

Flags/env: `--autostart` (skip gate, dev only), `--no-busybox`,
`--no-publish`; env `KERN_BARE_PERSIST=cache|userdata|ramfs`,
`KERN_BARE_GATE_MS=<n>`, `KERN_CAM_VERBOSE=1` (camd printf trace to
serial), `SKIP_KERNEL=1` / `SKIP_KERN=1` (reuse build products).
Verified: `serial shell disabled (release build)` in the boot log,
no `bare-sh>` prompt, gate + QR working, zero `bare-sh>`/busybox
strings in the binary and no `/bin` in the ramdisk.

## Results log

**2026-12-07 — first bare boot works (M1).**  `fastboot boot` of the
bare image (sha256 `d5b68734…`): kernel boots with the template
cmdline (`console=ttyHSL0,115200,n8 …`), then kern-as-PID1 logs
`mounted proc/sysfs/devtmpfs`, `fb0: /dev/graphics/fb0 -> /dev/fb0
ready`, forks the shell (pid 166), which opens `/dev/ttyHSL0`.  The UI
comes up responsive on screen (operator-verified), in-process camd
launches `[5.7s] kern-nexus camera: launched in-process camd`, and the
CPP firmware loads from the initramfs rootfs (`read
cpp_firmware_v1_2_0.fw (16384 bytes) from /lib/firmware/…`, FW
`0x10020003`).  Serial shell verified end-to-end: `help`, `version`,
`status` (fb0/graphics/event1/event2/ttyHSL0/bcm2079x/video0/kmsg/
urandom all present), `ls`, and `reboot bootloader` → clean
`Restarting system with command 'bootloader'` back to fastboot.

Lessons folded into the implementation: (a) the shell must open the
tty `O_NONBLOCK` and set `CLOCAL` itself — a blocking serial open
waits for carrier forever when no init set CLOCAL (this was the
"shell silent" bug of the first build); (b) serial capture needs an
**exclusive reader** — a second tio/python reader on the same
adapter receives nothing while another reader is attached (several
"dead serial" red herrings traced to this).

**2026-12-07 (later) — camera + QR work in bare boot.**  The first
camera attempts failed with a ~30 s freeze then an empty preview.
Verbose camd tracing (`KERN_CAM_VERBOSE=1`, experiment only) showed
`VIDIOC_STREAMON` returning `ETIMEDOUT`: in a bare boot there is no
ueventd, so the kernel's `request_firmware` for the CPP blob waits out
its full 60 s uevent timeout before the fallback direct read — past
camd's stream-on ACK deadline, so the camd child exited and no frame
was ever published (`frame_seq=0`).  Fix: kern-as-PID1 now includes a
**firmware servant** (forked beside the shell) that listens for kernel
uevents, maps `FIRMWARE=` to the sysfs entry, and serves the blob from
the initramfs `/lib/firmware` (`fw: served cpp_firmware_v1_2_0.fw ->
fda04000.qcom,cpp (16384 bytes)`), with a sysfs-scan abort safety net
for missed uevents.  (3.4 names sysfs entries by device, not file, so
the FIRMWARE= env is the only source of the mapping.)  After this:
live preview and QR scan work in bare boot (operator-verified), no
freeze.  Two smaller bare-only gotchas fixed along the way: camd
needs `/tmp/kern` to exist (its `mkdir` is single-level), and the
serial shell must open the tty non-blocking + set `CLOCAL` itself.

**Framebuffer hygiene.**  The bootloader's continuous splash shows
the previous run's last frame until kern's first commit.  The
framebuffer is now zeroed at PID1 setup, in `bsp_display_start()`
(before LVGL creation), on serial-shell reboot/poweroff, in
`bsp_pmic_power_off()` (the fbdev scrub was previously ESP-only and
never ran on this port), and on the bare `esp_restart()` path in the
kern stub (which otherwise `exit(0)`s — a kernel panic as PID1).
Residual: a panic/watchdog warm reboot still shows the stale frame
during the next kernel boot until PID1 clears it (~4.6 s); the release
power-off RAM wipe does not cover this case (it triggers on the
power-off path only, over free pages, and fbdev smem is a reserved
carveout) — the explicit clears above are the layer for it.

**2026-12-07 (later still) — Vol+ gate + persistence verified.**
The gate runs after the shell/fw forks (serial live during the
window; `kern_bare.autostart=1` / `kern_bare.gate_ms=` cmdline knobs
for dev cycles): hold Vol+ → kern starts (EVIOCGKEY initial state or
key event inside the 8 s window); timeout → framebuffer cleared,
plain restart to the boot partition.  Verified both paths on device
(press → UI up; no press → `Restarting system.` → Android boot,
`bootreason=reboot`).  One bug found en route: plain restart must use
`LINUX_REBOOT_CMD_RESTART`, not RESTART2 with a NULL reason (EFAULT;
the gate's fail-open start covered it until fixed).  Persistence:
PID1 mounts the cache partition (`mmcblk0p27`, ext4) on `/data` by
default (`kern_bare.persist=cache|userdata|ramfs`; never formats,
falls back to ramfs on failure) — a shell-created marker file
survived a reboot on cache, and QR scanning works with the
cache-backed `/data`.  Shell choice for the future: TWRP carries
toybox 0.7.6, but it is Bionic-dynamic (`/sbin/linker`, Android 28) —
extracting it bare would drag linker+libs along; a static build from
source (toybox or busybox, either is fine) is the cleaner path if the
native CLI ever outgrows this list.

**2026-12-07 (latest) — flashed-recovery release test.**  A release
bare image (wipe-enabled kernel via `KERN_BARE_WIPE=1`, non-verbose
camd, gate active, cache persistence) was flashed to the **recovery**
partition and booted via `adb reboot recovery`: Vol+ at the gate
started kern from the installed recovery image, and UI power-off then
took the full release path — `wipe: poweroff marker found`, 1500 MB
wiped on the wipe boot, then power-off.  Gate timeout from the
installed image also verified: no Vol+ → plain restart → Android
boot partition.

**Dual-variant builds (2026-12-07).**  One tree builds both firmwares:
the shipped TWRP-context image (`scripts/build-all.sh`, defaults) and
the bare image (`scripts/build-image-bare.sh`, `KERN_BARE_INIT=ON` +
in-process camd).  Everything bare-specific is compiled out by
default — `bare_init.c` is wholly `#ifdef KERN_BARE_INIT`, the kern
`esp_restart` override likewise, kernel differences are build-time
profile/flag choices (`CONFIG_DEVTMPFS=y` via a filtered keep-list
copy, wipe on/off) into separate build dirs (`ko/` vs `ko-bare/`,
`nexus5/` vs `nexus5-bare/`) from the same linux tree.  The two
framebuffer-clear spots in `bsp_nexus5.c` are bare-guarded so a
shipped build is unchanged by this branch (cherry-pick them to master
deliberately if wanted there); the armhf toolchain ccache launcher is
the one intentional shared change (build acceleration only, no
output difference).  Both variants compile-checked after the guards;
bare boot re-verified (`framebuffer cleared` at PID1 setup, gate
skipped via autostart, UI up).

**2026-12-07 (latest) — busybox sub-shell.**  The native CLI remains
the primary serial shell; its `sh` command forks+execs a static ARM
busybox (`/bin/sh` in the initramfs, built by
`scripts/build-busybox.sh` from busybox 1.36.1: seeded
android_defconfig resolved in batch mode, `CONFIG_STATIC` forced on
the resolved config, TC/SELINUX off) and returns to the native prompt
on `exit`.  Verified on device: busybox prompt, `mount` (proc/sysfs/
devtmpfs/cache-on-/data), `uname`, clean exit, reboot to fastboot.
Build lessons: busybox's kconfig `conf` prompts for every NEW symbol
in oldconfig/defconfig modes here (seed the KBUILD_DEFCONFIG file and
it resolves in batch mode), `silentoldconfig` refuses redirected
stdin, and a PATH ccache wrapper named as the cross compiler makes
ccache recursively invoke itself — busybox builds uncached (~2 min);
kern/kernel builds keep ccache.  Rollback from fastboot:
`fastboot flash recovery artifacts/kern-nexus-recovery-release.img` (shipped
TWRP+kern image) or the TWRP template
`artifacts/twrp-3.7.0_9-HH.R.17-MADV_WIPEONFORK.img`.  The `boot`
partition (Android) is never touched by this experiment.
