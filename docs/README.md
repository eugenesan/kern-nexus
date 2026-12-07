# kern-nexus documentation

Start with the blueprint; it is the overview and the coding-agent brief.

| document | read it for |
|---|---|
| [status.md](status.md) | **read first**: what works today, known gaps, decisions, next tasks |
| [agent-bootstrap.md](agent-bootstrap.md) | the prompt for a new session (rules, layout, device loop, first tasks) |
| [kern-nexus-blueprint.md](kern-nexus-blueprint.md) | target, architecture, boot modes, port layout, ordered work |
| [build-and-deploy.md](build-and-deploy.md) | toolchain, kernel/Kern builds, LVGL/mbedTLS, ramdisk/image, TWRP modes, flash/deploy |
| [hardware.md](hardware.md) | measured nodes and wiring: display/input/power, camera, NFC, UART, air gap |
| [bitcoin.md](bitcoin.md) | unified opt-in sighash (tagged SHA256; XBT BLAKE2b block/PoW), libwally port, SeedKeeper, parity |
| [kernel-and-wipe.md](kernel-and-wipe.md) | kernel branch, power-off RAM wipe |
| [kernel-camera.md](kernel-camera.md) | camera_V2/CPP buffer ownership, y-only path, teardown, diagnostics |
| [SAFE-POINTS.md](SAFE-POINTS.md) | known-good states, branch map, rollback |
| [STAGE1-CAMERA-IN-PROCESS.md](STAGE1-CAMERA-IN-PROCESS.md) | camd-in-kern experiment (default off) |
| [UPSTREAM-PORTABILITY.md](UPSTREAM-PORTABILITY.md) | what upstream adoption of unified sighash/SeedKeeper needs |
| [REVIEW-2026-12-06.md](REVIEW-2026-12-06.md) | security/code/docs audit of 2026-12-06 |
| [archive/bringup-plan.md](archive/bringup-plan.md) | archived bring-up phases, exit criteria and test matrix |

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
