# Bare-init experiment: kern as PID 1 (no TWRP, no userspace)

**Status:** experiment on branches `exp-bare-init` (outer + kern) and
`airgap-cam-wipe-exp-bare` (linux).  Not merged to `master`; shipped
builds are unaffected (everything bare is behind `KERN_BARE_INIT=ON`).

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
  (`scripts/build-bare-image.sh`; tracked profiles keep `=n` — TWRP's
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

```sh
KERN_NEXUS_BUILD=/tmp/kern-nexus bash scripts/build-bare-image.sh
# -> /tmp/kern-nexus/boot-kern-bare.img
fastboot boot /tmp/kern-nexus/boot-kern-bare.img
# serial (ttyUSB0, 115200 8N1): kern-nexus bare: … logs, then bare-sh>
```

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

Next: operator QR-scan test on the bare UI (camera pipeline in bare
boot), then Vol+ gating and persistence as later milestones.
