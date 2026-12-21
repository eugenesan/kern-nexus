# artifacts/

Build inputs that must live in the checkout.  Everything generated goes to
`/tmp` by default:

| path | what |
|---|---|
| `$KERN_NEXUS_BUILD/ko/` | kernel build (`zImage-dtb`, `.config`, log) |
| `$KERN_NEXUS_BUILD/kern-nexus` | legacy standalone kern binary |
| `$KERN_NEXUS_BUILD/boot-kern-bare-<kind>-*.img` (+ `.manifest`) | boot images (`fastboot boot` or recovery flash) and sidecar manifests |
| `/tmp/kern-nexus/artifacts/deps/mbedtls-armhf/` | static ARM mbedTLS install |
| `/tmp/kern-nexus/artifacts/deps/mbedtls-host/` | static host mbedTLS install |
| `/tmp/kern-nexus/artifacts/deps/zlib-armhf/` | static zlib install |

Override the roots with `KERN_NEXUS_TMP`, `KERN_NEXUS_BUILD` or
`KERN_NEXUS_DEPS`; see `scripts/env.sh`.

The build tree is on tmpfs, so it is lost on reboot.  Re-run
`scripts/build-deps.sh` after a reboot, or point the roots at a persistent disk.

## Published images

Final images are published here by the image builders (gitignored;
this directory is the one exception to "generated files go to /tmp"):

| path | what |
|---|---|
| `kern-nexus-bare-7.3-dev.img` (+ `.manifest`) | latest bare **7.3 dev** image (default kernel; shell+busybox, early-boot wipe/marker support; `fastboot boot` only) |
| `kern-nexus-bare-7.3-release.img` (+ `.manifest`) | latest bare **7.3 release** image (default kernel; no shell, wipe kernel; flash to `recovery`) |
| `kern-nexus-bare-6.16-dev.img` (+ `.manifest`) | latest bare **6.16 dev** image (`--kernel 6.16`; shell, early-boot wipe/marker support; `fastboot boot` only) |
| `kern-nexus-bare-6.16-release.img` (+ `.manifest`) | latest bare **6.16 release** image (`--kernel 6.16`; no shell, wipe kernel; flash to `recovery`) |
| `kern-nexus-bare-3.4-dev.img` (+ `.manifest`) | latest bare **3.4 dev** image (`--kernel 3.4`; shell+busybox, no-wipe kernel; `fastboot boot` only) |
| `kern-nexus-bare-3.4-release.img` (+ `.manifest`) | latest bare **3.4 release** image (`--kernel 3.4`; no shell, wipe kernel; flash to `recovery`) |
| `kern_simulator` | host simulator binary (built from `kern/simulator/`; run via `scripts/run-simulator.sh`, default 540×960) |

```sh
bash scripts/build-image.sh --dev       # publishes kern-nexus-bare-7.3-dev.img (+ .manifest)
bash scripts/build-image.sh --release   # publishes kern-nexus-bare-7.3-release.img (+ .manifest)
bash scripts/build-all.sh               # builds/publishes both + simulator
```

Publishing copies the fresh image and its sidecar `<image>.img.manifest`
(image sha256, fingerprint block and `bootimg.py` pack args) to the
fixed names above, overwriting the previous files; re-publishing
identical files is a no-op.  (Timestamped rotation was removed.)
