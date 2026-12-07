# kern-nexus documentation

Start with [status.md](status.md); it is the current picture and the
new-session entry point (session rules, layout, device loop, next tasks).

| document | read it for |
|---|---|
| [status.md](status.md) | **read first**: what works today, session start/hard rules, known gaps, decisions, verification recipes, next tasks, branch map/rollback |
| [design.md](design.md) | target, architecture, boot/delivery model, port layout, camera/NFC/sighash/kernel design |
| [build-and-deploy.md](build-and-deploy.md) | toolchain, kernel/Kern builds, LVGL/mbedTLS, ramdisk/image, TWRP modes, flash/deploy, in-process camd build + log dumps |
| [hardware.md](hardware.md) | measured nodes and wiring: display/input/power, camera (incl. the unsafe front-camera path, §5.5), NFC, UART, air gap |
| [bitcoin.md](bitcoin.md) | unified opt-in sighash (tagged SHA256; XBT BLAKE2b block/PoW), libwally port, SeedKeeper, parity, upstream adoption (§5) |
| [kernel-and-wipe.md](kernel-and-wipe.md) | kernel branch/config, power-off RAM wipe |
| [kernel-camera.md](kernel-camera.md) | camera_V2/CPP buffer ownership, y-only path, teardown, diagnostics |
| [bare-init.md](bare-init.md) | experimental: kern as PID 1 on a bare kernel (no TWRP/userspace), serial shell |
| [archive/bringup-plan.md](archive/bringup-plan.md) | archived bring-up phases, exit criteria and test matrix |
| [archive/SAFE-POINTS.md](archive/SAFE-POINTS.md) | historical safe points and the 2026-12-04 rebase map (live map: status.md §8) |
| [archive/STAGE1-CAMERA-IN-PROCESS.md](archive/STAGE1-CAMERA-IN-PROCESS.md) | Stage 1 in-process camd experiment record (live summary: status.md §5) |
| [archive/REVIEW-2026-12-06.md](archive/REVIEW-2026-12-06.md) | 2026-12-06 security/code/docs audit and dispositions |
| [archive/UPSTREAM-PORTABILITY.md](archive/UPSTREAM-PORTABILITY.md) | full unified-sighash/SeedKeeper portability assessment (summary: bitcoin.md §5) |
| [archive/agent-bootstrap.md](archive/agent-bootstrap.md) | superseded session prompt (now status.md §0) |

Reference material lives in the sibling `../krux-nexus` tree:

* `../krux-nexus/README.md` — the working Linux/TWRP/Krux port;
* `../krux-nexus/docs/build-guide.md` — the build detail this project
  inherits;
* `../krux-nexus/docs/memory-wipe-state.md` — the verified wipe trace;
* `../krux-nexus/docs/cam-state.md` — the camera path and its pitfalls;
* `../krux-nexus/docs/nfc-transport.md` — the BCM2079x contract;
* `../krux-nexus/krux/src/nfc.py`, `seedkeeper.py`, `seedkeeper_sc.py` —
  the protocol references;
* `../krux-nexus/krux/vendor/embit` — the unified-sighash reference and
  vectors.

## Verification assets

* `kern/main/core/test/` — host suites, including the 166-vector unified
  sighash test (`test_unified.c`/`vectors.c`); `tools/sighash/` keeps only
  the vector generator.
* `tools/bringup/` — static placeholder and the boot-chain image recipe.
* `tools/check-airgap.py` — kernel/ramdisk wireless gate.
* `tools/serial-cmd.py` — host UART helper.
