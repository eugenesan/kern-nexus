# artifacts/

Build inputs that must live in the checkout.  Everything generated goes to
`/tmp` by default:

| path | what |
|---|---|
| `$KERN_NEXUS_BUILD/ko/` | kernel build (`zImage-dtb`, `.config`, log) |
| `$KERN_NEXUS_BUILD/kern-nexus` | static ARM binary |
| `$KERN_NEXUS_BUILD/ramdisk-kern*` | TWRP ramdisk with the kern stub |
| `$KERN_NEXUS_BUILD/boot-kern-*.img` | boot images (`fastboot boot` or recovery flash) |
| `/tmp/kern-nexus/artifacts/deps/mbedtls-armhf/` | static mbedTLS install |
| `/tmp/kern-nexus/artifacts/deps/zlib-armhf/` | static zlib install |
| `twrp-3.7.0_9-HH.R.17-MADV_WIPEONFORK.img` | boot-image header/ramdisk template |

Override the roots with `KERN_NEXUS_TMP`, `KERN_NEXUS_BUILD` or
`KERN_NEXUS_DEPS`; see `scripts/env.sh`.

`scripts/build-image-recovery.sh` writes the standard image to
`$KERN_NEXUS_BUILD/boot-kern-recovery-release.img` (or `...-dev.img` with
`--dev`).  The image is flashed to the **recovery** partition
(`mmcblk0p20`), never to `boot`.

The build tree is on tmpfs, so it is lost on reboot.  Re-run
`scripts/build-mbedtls.sh` and `scripts/build-zlib.sh` after a reboot, or
point the roots at a persistent disk.

## Published images

Final images are published here by the image builders (gitignored;
this directory is the one exception to "generated files go to /tmp"):

| path | what |
|---|---|
| `kern-nexus-recovery-dev.img` | latest **dev** image: recovery dev build (adb on; `fastboot boot` this) |
| `kern-nexus-recovery-release.img` | latest **release** image: sealed recovery build (flash to `recovery`) |
| `kern-nexus-bare-dev.img` | latest bare **7.3 dev** image (default kernel; shell+busybox, early-boot wipe/marker support; `fastboot boot` only) |
| `kern-nexus-bare-release.img` | latest bare **7.3 release** image (default kernel; no shell, wipe kernel; flash to `recovery`) |
| `kern-nexus-bare-6.16-dev.img` | latest bare **6.16 dev** image (`--kernel 6.16`; shell, early-boot wipe/marker support; `fastboot boot` only) |
| `kern-nexus-bare-6.16-release.img` | latest bare **6.16 release** image (`--kernel 6.16`; no shell, wipe kernel; flash to `recovery`) |
| `kern-nexus-bare-3.4-dev.img` | latest bare **3.4 dev** image (`--kernel 3.4`; shell+busybox, no-wipe kernel; `fastboot boot` only) |
| `kern-nexus-bare-3.4-release.img` | latest bare **3.4 release** image (`--kernel 3.4`; no shell, wipe kernel; flash to `recovery`) |
| `kern_simulator` | host simulator binary (built from `kern/simulator/`; run via `scripts/run-simulator.sh`, default 540×960) |

```sh
bash scripts/build-image-recovery.sh --dev       # publishes kern-nexus-recovery-dev.img
bash scripts/build-image-recovery.sh --release   # publishes kern-nexus-recovery-release.img
bash scripts/build-image-bare.sh --dev           # publishes kern-nexus-bare-dev.img
bash scripts/build-image-bare.sh --release       # publishes kern-nexus-bare-release.img
bash scripts/build-all.sh                        # recovery pair (both published)
```

Publishing moves the previous file, unchanged, into a dated directory
and copies the fresh build output to the fixed name above.
Re-publishing an identical image is a no-op.  Older local folders
(`local-YYYYMMDD/…`) were migrated into the dated layout on 2026-12-06.
