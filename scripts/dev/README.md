# scripts/dev — device development helpers

Tracked helpers for driving a running bare-dev device over UART/ACM.
Build entry points stay in `scripts/`; host tests live in `scripts/test/`.
Local one-off experiments remain in the gitignored `artifacts/devtools/`
(inventory below) and are not part of the build.

| script | purpose |
|---|---|
| `uart_exec.py` | Run busybox commands over a serial shell (`uart_exec.py DEV CMD...`; DEV is e.g. `/dev/ttyACM0` or `/dev/ttyUSB0`). Resyncs native shell → `sh`, runs commands. |
| `uart_capture.py` | Capture the UART console (`/dev/ttyUSB0`) for N seconds to a log file. |
| `push-kern.py` | Hot-push a new kern/busybox binary to a running bare-dev device (gzip+base64, md5-verified) and relaunch in place. |
| `screen-grab.py` | Grab `/dev/fb0` pages over ACM (`dd|gzip|base64`) to PNG. |
| `serial-cmd.py` | Send a few commands to the UART shell (115200 8N1). |
| `deploy.sh` | `dev`: adb-push kern (legacy/TWRP contexts); `fastboot`: RAM-boot a built bare dev image; `recovery`: flash sealed bare release to the recovery partition (asks). Never flashes `boot`. |
| `ymodem-transfer.py` | YMODEM-1K send/recv over UART/ACM (device `rx`/`sx` builtins); `push-kern.py --ymodem` uses the same core. |
| `reboot-fastboot.sh` | Clear wipe marker, native reboot, adb fallback; exits 0 only in fastboot. |

## artifacts/devtools inventory (local only, gitignored)

Historical one-off helpers accumulated during bring-up.  Duplicates
were removed 2026-12-18 (`uart_acm1_cmds.py`, `uart_tmp_cmds.py` —
byte-identical to `uart_acm_cmds.py`; `fb_grab.py`,
`fb_grab2_acm1.py` — superseded by `screen-grab.py`).  Remaining files
are kept locally for reference/reuse; promote anything needed
repeatedly into this directory (generalized, no hardcoded node) instead
of editing copies here.

| file | disposition |
|---|---|
| `cdp_probe.py` | one-off CDP/websockets probe; keep local |
| `check_bare_manifest.py` | obsolete (manifest feature removed) |
| `churn_analyze.py` | history-analysis one-off |
| `fb_grab2.py` | legacy framebuffer grab; superseded by `screen-grab.py` |
| `uart_acm.py`, `uart_acm_exec.py`, `uart_acm_fixed.py`, `uart_acm2.py`, `uart_acm_send.py`, `uart_acm_cmds.py` | ACM shell experiments; use `uart_exec.py` |
| `uart_arbitrate.py`, `uart_arbitrate2.py` | arbitration probes (exe identity / partition hash) |
| `uart_dmesg.py` | dmesg dump variant; use `uart_exec.py ... dmesg` |
| `uart_hashtest.py`, `uart_verify.py` | recovery/boot verify flows (recovery variant retired) |
| `uart_reboot.py` | superseded by native-shell `reboot` via `uart_exec.py` |
| `uart_recoveryboot.py` | obsolete (recovery variant retired) |
| `uart_wipe_timing.py` | wipe timing experiment |

See `docs/dev-parity.md` for the plan to reach ADB parity over
UART/ACM (stable shell, YMODEM-1K bulk transfer over ACM).
