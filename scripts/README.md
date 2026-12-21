# scripts/

Build, image, test and device helpers for `kern-nexus`.  Generated output
goes under the target root (`KERN_NEXUS_TMP`, default `/tmp/kern-nexus`)
in `artifacts/{build,deps,tests}`; `scripts/env.sh` defines the paths and
the shared kernel-selection helpers.  Detailed build/deploy guidance lives
in [docs/build.md](../docs/build.md).

## Top-level scripts

| script | usage / purpose |
|---|---|
| `build-all.sh` | `bash scripts/build-all.sh [--kernel 3.4\|6.16\|7.3] [--clean]` — full reproducibility path: `build-deps.sh`, `build-tests.sh`, `run-tests.sh`, `build-simulator.sh`, then bare dev + release images for the selected kernel and publishes them. |
| `build-kernel.sh` | `bash scripts/build-kernel.sh [--kernel KIND] [--no-wipe\|--wipe] [--config] [--save-config] [--clean] [--out DIR] [--jobs N]` — build 3.4/6.16/7.3 kernel from the shared `../linux` tree (`KERNEL_TREE`) using tracked `components/nexus5/kernel-configs/*.config`. `--no-wipe` is 3.4-only. |
| `build-image.sh` | `bash scripts/build-image.sh [--dev\|--release] [--kernel KIND] [--autostart] [--no-autostart] [--no-busybox] [--no-publish] [--clean]` — build the bare initramfs image with in-process camd, pack via `bootimg.py`, write the sidecar `.manifest` (sha256, fingerprint, pack args), and publish `artifacts/kern-nexus-bare-<kind>-<variant>.img(.manifest)`. Dev is `fastboot boot` only; release is flashed to `recovery`. |
| `build-deps.sh` | `bash scripts/build-deps.sh [--clean] [--only arm\|host]` — build pinned mbedTLS 3.6.7 (ARM firmware + native host) and zlib 1.3.1 (ARM) from cached tarballs in `artifacts/downloads/`. Called by `build-image.sh` (`--only arm`) and `build-simulator.sh` (`--only host`). |
| `build-tests.sh` | `bash scripts/build-tests.sh` — build and run cUR's own host test suite from a disposable copy under `$KERN_NEXUS_TESTS/cur` (keeps the submodule pristine). |
| `run-tests.sh` | `bash scripts/run-tests.sh` — run the remaining host suites (SeedKeeper, sighash, QR/k_quirc, kern core). Called with `build-tests.sh` by `build-all.sh`. |
| `build-busybox.sh` | `bash scripts/build-busybox.sh [--clean]` — fetch/cross-build static ARM busybox 1.36.1 for the bare dev shell; `BUSYBOX_FORCE=1` rebuilds. |
| `build-fsck.sh` | `bash scripts/build-fsck.sh [--clean]` — fetch/cross-build static ARM e2fsck 1.47.2 for bare Check Flash and BCB reformat; `FSCK_FORCE=1` rebuilds. |
| `build-simulator.sh` | `bash scripts/build-simulator.sh [--pcsc\|--no-pcsc] [--no-publish] [--clean]` — build the host LVGL simulator and publish `artifacts/kern_simulator`. PC/SC NFC backend is ON by default. |
| `run-simulator.sh` | `bash scripts/run-simulator.sh [WIDTHxHEIGHT] [--width W] [--height H] [--data-dir DIR] [sim args...]` — run the published simulator (default 540×960). |
| `build-kern.sh` | `bash scripts/build-kern.sh [--clean]` — legacy standalone non-bare `kern-nexus` binary (`$KERN_NEXUS_BUILD/kern-nexus`, external camd path); bare images use `build-image.sh` and do not consume it. |
| `env.sh` | Sourced by build scripts: defines `KERN_NEXUS_TMP/BUILD/DEPS/TESTS/ARTIFACTS`, safe clean helpers (`kern_clean_target`, `kern_clean_generated_roots`), and shared `kernel_kind_normalize` / `kernel_resolve_tree` selection/validation. Not run directly. |
| `bootimg.py` | `bootimg.py unpack <boot.img> <outdir>` or `bootimg.py pack <kernel> <ramdisk> <out.img> [--cmdline S] [--extra-cmdline S]` — inspect or pack an `ANDROID!` boot image using embedded measured hammerhead header defaults (see `docs/hardware.md` §1 and `docs/build.md` §4). |
| `image-fingerprint.py` | `python3 scripts/image-fingerprint.py <boot.img> [...]` — print file SHA-256, layout, logical SHA-256 and 4 BIP39 words matching Analyze Device. Called by `build-image.sh`. |

## Subdirectories

| directory | documentation |
|---|---|
| `dev/` | Device helpers over UART/ACM (shell exec, YMODEM transfer, push-kern, screen grab, reboot-fastboot, deploy) — see [`dev/README.md`](dev/README.md). |
The former `scripts/test/` directory was retired: its scripts moved to
top-level `build-tests.sh` and `run-tests.sh`; the old air-gap/security
gates were replaced by `components/nexus5/kernel-configs/all.banlist`,
enforced by `build-kernel.sh`.

Individual build scripts accept `--clean` and document extra environment
overrides in their header comments; the target/kernel selection is
normalized once in `env.sh`.
