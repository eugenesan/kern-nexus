# Bare dev parity with the retired recovery/ADB workflow

Status: **plan** (2026-12-18).  The TWRP-context recovery variant
(`build-image-recovery.sh`, `components/init-stub/`) is retired.  The
bare dev image is now the only development platform, accessed over the
native shell on UART and USB ACM.  This document records what ADB used
to provide, what bare dev already provides, and the remaining work to
reach parity — in particular bulk file transfer over ACM.

## What ADB provided in the recovery variant

| capability | how it was used |
|---|---|
| Interactive root shell | `adb shell`, `start-kern`, `start-adb`/`start-serial` recovery |
| Fast bulk file push/pull | `adb push`/`adb push` of kern/camd/firmware/logs at USB speed |
| Programmatic command execution | scripted `adb shell '<cmd>'` with exit codes |
| Log/dmesg access | `adb shell dmesg`, pulling `/data/kern/fw.log`, camd logs |
| Reboot control | `adb reboot bootloader`, `setprop ctl.restart kern` |
| Screen capture | framebuffer readback (also via `dd` + base64 over shell) |
| Port forwarding / sideload | `adb forward`, TWRP sideload (repair path; not needed for kern dev) |

## What bare dev already provides

- Native serial CLI on **UART** (`ttyHSL0` → host `/dev/ttyUSB*`) and
  **USB ACM** (`ttyGS0` → host `/dev/ttyACM*`), poll-multiplexed
  (`kern_bare.acm=0` opts out of ACM).  Dev images autostart; release
  images have no shell at all.
- Busybox sub-shell (`sh` command in the native shell) with the usual
  applets (`ls`, `cat`, `dd`, `md5sum`, `sha256sum`, `tar`, `ps`, rests).
- `scripts/dev/push-kern.py`: hot-push kern/busybox over UART/ACM
  (gzip+base64, md5-verified, native `relaunch`) — works today but is
  slow at 115200 baud for multi-MB binaries and has the parked
  two-kern race (see `status.md` §7).
- `scripts/dev/screen-grab.py`: framebuffer page0 PNG over ACM
  (`dd|gzip|base64`, half/full resolution).
- Kernel log on console + `dmesg` in the busybox shell; kern/camd logs
  under `/data/local/tmp/kern-*.log` and `/tmp/kern/`.
- Native shell `reboot [bootloader|recovery|android|-f]` and
  `reboot-bootloader` helper to return to fastboot.

## Gaps to close

1. **Bulk transfer speed (main gap).**  Base64-over-115200 UART takes
   minutes for a ~3.6 MB kern binary and has no resume; a wedged
   transfer can strand the shell.  ACM is USB bulk underneath, so the
   same protocol over ACM should run orders of magnitude faster.
2. **Shell stability.**  ACM gadget resets / host node renumbering after
   reboot (ACMs flip; an unrelated ACM may be attached — prefer the
   UART helpers or pin by USB serial), DTR handling on open, and
   resync after a previous busybox `sh` session.  UART is the stable
   fallback; ACM must never be the only way back.
3. **File sync ergonomics.**  No `adb push`-equivalent with directory
   sync, resume, or checksum verification as one command.
4. **Programmatic execution.**  `scripts/dev/uart_exec.py` drives
   busybox commands over UART/ACM today, but exit codes are inferred
   from prompts; a structured `exec` marker (`rc=N` trailer) would
   make host automation reliable.
5. **Log streaming.**  No `logcat`-equivalent; `dmesg`/log files plus
   polling suffice for now.

## Plan

### Phase 1 — stable shell (no new protocol)

- Keep both transports always: native shell on UART **and** ACM in dev
  builds; host helpers (`scripts/dev/uart_exec.py`) take an explicit
  device path and resync (`exit` → native prompt → `sh`) before running.
- Document the ACM node-flip/unrelated-device pitfall in
  `scripts/dev/README.md`; prefer UART for automation, ACM for display.
- Add an exit-code trailer convention to busybox command batches
  (`echo rc=$?`) in `uart_exec.py` so callers can assert success.

### Phase 2 — bulk transfer over ACM (YMODEM-1K)

Goal: `adb push`-equivalent speed over ACM without base64 overhead.

- **Device side:** add a native-shell `rx <path>` / `sx <path>` builtin
  in `components/nexus5/bare_init.c` implementing YMODEM with 1 KiB
  blocks (SOH/STX framing, CRC-16, ACK/NAK, filename/size header block,
  EOT, null-pad last block).  Write to a temp path then rename; fsync
  and report byte count + md5 on completion.  Keep it out of release
  builds (`KERN_BARE_SHELL` only).
- **Host side:** `scripts/dev/ymodem-transfer.py` (pure stdlib):
  open the ACM/UART node with DTR asserted, send `rx`, stream the file
  in 1 KiB windows with retransmission, verify device-reported md5.
  Support `--resume` by querying the partial size (YMODEM filename
  block carries size; resume = restart from size offset or truncate —
  simplest: delete partial and restart, documented).
- ZMODEM is explicitly out of scope initially (YMODEM-1K is enough for
  multi-MB binaries sub-second over ACM bulk; add only if resume/flow
  control proves painful).
- Wire `push-kern.py` to prefer `rx` over ACM when available, falling
  back to the current gzip+base64 path over UART.

### Phase 3 — file-sync ergonomics

- `scripts/dev/file-sync.py`: push/pull single files and directories
  (`rx`/`sx` under the hood), print transferred sizes + md5s, dry-run
  listing.  Replace ad-hoc `dd|base64` one-liners in docs.
- Keep `screen-grab.py` as a thin client of the same transport helpers.

### Phase 4 — retire remaining ADB assumptions

- Remove `adb` from all dev recipes in `docs/build.md`/`status.md`
  (done for the main paths with the recovery retirement).
- Keep `scripts/dev/deploy.sh fastboot` (RAM-boot a built image) and
  `recovery` (flash sealed bare release to the recovery partition) as
  the only fastboot entry points; document never flashing `boot`.

## Non-goals

- No network stack, Wi-Fi, or adb daemon in the bare image (air-gap
  rules in `AGENTS.md` still apply: NFC is the only wireless interface).
- No port forwarding/sideload parity (not needed for kern development;
  stock TWRP can still be flashed to `recovery` temporarily for repair,
  then the bare release re-flashed).
