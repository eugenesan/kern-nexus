# Bare dev parity with the retired recovery/ADB workflow

Status: **Phases 1–2 implemented and live-tested** (2026-12-18); Phase 3 partially (see below).  The TWRP-context recovery variant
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

### Phase 1 — stable shell (no new protocol) — DONE

- Native shell on UART **and** ACM in dev builds, now as separate
  per-transport children spawned/respawned by the PID 1 supervisor
  (`bare_shell_one("uart"|"acm")` in `bare_init.c`): a YMODEM transfer
  or wedged busybox on one transport no longer blocks the other, and a
  killed shell child is respawned (verified live: kill ACM shell →
  supervisor log + new pid).  `scripts/dev/uart_exec.py` takes an
  explicit device path, asserts DTR/RTS, resyncs
  (`exit` → native prompt → `sh`), and appends an `echo __RC__$?`
  trailer per command (prints `[rc=N]`, exits with first failure).
- ACM node-flip/unrelated-device pitfall documented in
  `scripts/dev/README.md`; UART is the stable automation path.

### Phase 2 — bulk transfer over ACM (YMODEM-1K) — DONE (live-tested)

- Device: native-shell `rx <path>` / `sx <path>` builtins in
  `bare_init.c` (dev/shell builds only): 1 KiB blocks, CRC-16/CCITT,
  header block with filename+size, EOT handshake, 0x1A padding,
  last-block SOH-128/STX-1024 handling.  Raw termios for the transfer,
  restored afterwards; summary line printed only after completion.
- Host: `scripts/dev/ymodem-transfer.py send|recv` (pure stdlib,
  DTR assert, prompt sync before triggering `rx`/`sx`).
- `push-kern.py --ymodem` uses the same protocol core over its session
  fd (no lrzsz dependency), then md5-verifies in busybox.
- Measured live on device: 210 KiB round-trip (send+recv, md5 match)
  in ~0.7 s each; 3.8 MB kern binary push in ~12 s (vs minutes for
  gzip+base64 at 115200).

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

### Phase 3 — file-sync ergonomics — PARTIAL

- `ymodem-transfer.py` push/pull + `push-kern.py --ymodem` cover the
  main binary-transfer case.  A generic directory-sync wrapper
  (`file-sync.py`) is still TODO; screen-grab still uses
  `dd|gzip|base64` (works, slower) — migrate it to `sx` when convenient.

### Phase 4 — retire remaining ADB assumptions — DONE

- Recovery builder/init-stub/config retired; dev recipes in
  `docs/build.md`/`status.md` use bare dev + UART/ACM shell.
- `scripts/dev/deploy.sh fastboot` RAM-boots a built image;
  `recovery` flashes the sealed bare release (asks first).
- Reboot-to-fastboot: the bare native `reboot bootloader` path (BCB +
  direct IMEM magic write + RESTART2) still does not reliably enter
  fastboot on 6.16/7.3 (observed: Android boot).  Use
  `scripts/dev/reboot-fastboot.sh`, which clears the wipe marker,
  tries the native reboot, falls back to `adb reboot bootloader`,
  and only exits 0 once the device is actually in fastboot.

## Non-goals

- No network stack, Wi-Fi, or adb daemon in the bare image (air-gap
  rules in `AGENTS.md` still apply: NFC is the only wireless interface).
- No port forwarding/sideload parity (not needed for kern development;
  stock TWRP can still be flashed to `recovery` temporarily for repair,
  then the bare release re-flashed).
