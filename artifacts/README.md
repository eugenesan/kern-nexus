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

`scripts/build-image.sh` writes the standard image to
`$KERN_NEXUS_BUILD/boot-kern-standard-release.img` (or `...-audit.img` with
`KERN_SEAL=0`).  The image is flashed to the **recovery** partition
(`mmcblk0p20`), never to `boot`.

The build tree is on tmpfs, so it is lost on reboot.  Re-run
`scripts/build-mbedtls.sh` and `scripts/build-zlib.sh` after a reboot, or
point the roots at a persistent disk.

## Published images

Final image pairs are published here (gitignored; this directory is the
one exception to "generated files go to /tmp"):

| path | what |
|---|---|
| `kern-nexus-dev.img` | latest **dev** image: standard audit build (`KERN_SEAL=0`, adb on; `fastboot boot` this) |
| `kern-nexus-release.img` | latest **release** image: sealed standard build (flash to `recovery`) |
| `<YYYYMMDD-HHMMSS>/kern-nexus-{dev,release}.img` | previous pairs, rotated at publish time and named by their build time |

Publish after a successful build (and smoke test):

```sh
KERN_NEXUS_BUILD=/tmp/kern-nexus bash scripts/publish-images.sh
# or, at build time: KERN_PUBLISH_IMAGES=1 bash scripts/build-all.sh
```

Publishing moves the previous pair, unchanged, into a dated directory
and copies the fresh build outputs
(`boot-kern-standard-release{-audit,}.img` under `$KERN_NEXUS_BUILD`)
to the fixed names above.  Re-publishing an identical pair is a no-op.
Older local folders (`local-YYYYMMDD/…`) were migrated into the dated
layout on 2026-12-06.

## Boot-chain bootstrap

`$KERN_NEXUS_BUILD/boot-kern-bootstrap*.img` use `tools/bringup/placeholder.c`, not
the real kern binary.  They exist to prove TWRP → kern-init → `/opt/kern` →
`start-kern`/Vol+ before kern is buildable.  Do not treat them as releases.
