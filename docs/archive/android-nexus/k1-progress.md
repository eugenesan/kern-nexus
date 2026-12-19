# K1 progress log — kern on mainline kernel

Kernel: `linux/` branch `hammerhead/6.16` (6.16.12-msm8974,
`888dd1973524` + local `d2ef7b1` GPU-disable DTS commit, not yet pushed).
Config: `msm8974_defconfig` + kern flips (appended DTB, gzip kernel,
DRM_MSM/RMI4/full built-ins, EXT2/EXT4, configfs ACM). Build objects
in `/tmp/opencode/k1-ko` (ccache). Rescue userspace: static C launcher
(`tools/rescue-init.c`, PID1: mounts, waits for ttyMSM0, respawns
busybox sh) + kern-nexus busybox 1.36.1. All boots via `fastboot boot`
(boot.img v0 from the 3.4 template, 9.4 MiB) — nothing flashed.

## Boot attempts (2026-12-14, device 0643efdcf0eca63a)

| # | Image | Result |
|---|---|---|
| boot1 | rescue script v1 | Output stops at `msm_serial: detected port` (~2.1 s); device on boot logo. Intermittent failure, see race below |
| boot2 | same + `initcall_debug loglevel=8` | **Reaches shell.** Slows boot enough for deferred serial probe (returned `-517` ×3, registered 10.4 s) to finish before PID1 |
| boot3 | GPU-disabled DTB (d2ef7b1) + script v2 | Panic `Attempted to kill init` — `unable to open an initial console`: PID1 (busybox sh) started before ttyMSM0 registered, got no stdio, exited 0 |
| boot4 | script v3 (wait-for-tty loop + exec redirect) | Panic exit 1 after ~30 s loop — script-level console attach unreliable (blocking open / redirect semantics) |
| boot5 | C launcher PID1 | No panic (respawn loop), DRM binds (`fb0: msmdrmfb`, fbcon on panel) with GPU disabled, but `/bin/sh` missing (busybox `--install` child failed; kern busybox has no working installer path from PID1) → shell respawn loop with exit 127 |
| boot6 | C launcher + `/bin/sh` symlink + direct busybox exec | **Shell works.** All remote probes pass (below). Remaining launcher nits (mkdirs for /proc/sys/tmp, applet symlinks beyond sh) fixed in source for next boot |

**Root cause (boots 1/3/4):** console race. `msm_serial` probe of
`f991d000` (ttyMSM0) is deferred (`-517`) and registers after
`Run /init` on a fast boot. Kernel opens PID1's initial console
before registration → PID1 has no stdio → exits → panic.
kern's bare_init already opens its tty itself; on mainline it must
also **wait/retry** for the node (bounded), which the C launcher
proves. A kernel-side fix (earlier clock/pinctrl probe ordering)
is possible later but userspace must be robust regardless.

## Verified on device (boot6, remote via UART shell)

| Subsystem | Result |
|---|---|
| Serial console | ttyMSM0 @115200 (FT232 UART cable), kernel log + shell |
| Input | event0 `pm8941_pwrkey`, event1 `Synaptics PLG218` (RMI4 touch), event2 `gpio-keys` — same numbering kern hardcodes (still make it name-based) |
| Power | `battery` supply: capacity 95%, voltage_now 4268750, online=1; `bq24190-charger`: status=Full, type USB. **Bug found:** `battery/status` returns a garbage integer (varies per read, e.g. `-530198940`) instead of a string — kern's `bsp_pmic_get_charge_status` parser needs a fallback (or fix driver) |
| Backlight | `/sys/class/backlight/lcd-backlight` 200/255, writable (dim to 25 + restore executed; visual confirmation pending physical presence). Note name differs from 3.4 `lm3630` path in kern BSP |
| Display/fbdev | `/dev/fb0` (29,0) + `/dev/dri/card0,renderD128`; DSI status=connected; full-frame write 8294400 B exit 0 @108 MB/s. GPU disabled in DTS (no-IOMMU a3xx bind failure took DRM down before d2ef7b1). Visual pattern test pending |
| eMMC/partitions | mmcblk0 p1–p30 present; p25=system (ext4, LABEL=/), p27≈259 MiB = cache candidate. Read-only mount test inconclusive (busybox mount usage error) — redo |
| LEDs | `rgb:status` multi-led present (multi_intensity read OK) |
| I2C | i2c-0..4 present; lm3630a + RMI4 probed over QUP |

## Physical-presence tests (completed 2026-12-14 evening)

- [x] Touch: operator taps on kern UI responded (kerntest run);
  raw evdev capture decoded: MT tracking IDs 130/131,
  MT_X/Y 1017/750 and 632/654, pressure, BTN_TOUCH down/up (16
  events, foreground dd on the Synaptics node). RMI4 IRQ counts
  0 → 796 on GPIO5/fn12 across a touch batch.
- [x] Visual display: kern UI rendered on panel (operator-confirmed);
  fb0 solid fills red (light/washed red), green, white all
  rendered top-down (shell cat-loop fill rate ~7 s/frame is
  userspace-bound, not display). fb0 stride is 4352.
- [x] Backlight: 255 (max, operator-confirmed brighter) → 25
  (min, operator-confirmed dim) → 200 restore, sysfs readback
  agrees (actual_brightness tracks).
- [x] Keys: KEY_POWER (116) down/SYN/up on pm8941_pwrkey;
  KEY_VOLUMEUP (114/115) and KEY_VOLUMEDOWN on gpio-keys —
  clean press/release reports decoded from evdev captures.
- **Enumeration flip finding:** event-node numbering differs
  between boots (touch = event1 in boot10, event2 in boot11/12;
  pwrkey/gpio-keys swap similarly). Hardcoded eventN in kern
  would break intermittently on mainline — the by-name
  discovery in `a050f6e` is required, not cosmetic. (This also
  caused the long boot11 dd-capture confusion: early captures
  read the power-key node instead of touch.)
- **PMIC key pins (from krux-nexus `airgap/pmic-keys`):** the 3.4
  bug class is real on this hardware — qpnp-pin read PMIC pin
  registers and overrode only DT-specified fields; volume pins
  lacked `qcom,master-en`, so whichever pin PMIC retained with
  digital path off after a warm reboot was dead until cold boot
  (fix on 3.4 was DTB-only: `1bf1e0fa503` master-en +
  `acb586400b5` full pin descriptions). Mainline
  `pinctrl-spmi-gpio` differs structurally: `set_mode` always
  writes `EN_CTL = is_enabled << MASTER_EN_SHIFT`. Both volume
  keys + power verified working on 6.16 across multiple boots.
  Belt-and-braces mainline equivalent applied locally
  (`12dcd7e2fdf3`): explicit `input-enable` on
  `gpio_keys_pin_a` (fuel-gauge pin already had it); boot12
  re-verified KEY_VOLUMEUP. Watch item stands: re-verify keys
  after true warm-reboot cycles (PMIC registers survive warm
  reboot; our boots were fastboot-cycle boots).

## K1 remaining work (from feasibility §15, updated)

1. **BSP adaptations in kern-nexus** (runtime fallbacks, one binary
   for both kernels): ttyMSM0 fallback beside ttyHSL0 (5 files);
   input by device name; backlight path fallback
   (`lcd-backlight`); power_supply `usb`→`bq24190-charger`
   fallback + battery-status garbage workaround; fb commit via
   `FBIOPAN_DISPLAY` (MSMFB ioctl absent — fbdev emulation pan
   works); PID1 console wait/retry in bare_init.
2. **NFC framed-transport driver** port to `linux/` (new driver +
   DTS `bcm2079x@77` on BLSP1 I2C3 `f9967000` per 3.4 DTS —
   verify bus against mainline DTS labels) + test with kern NCI.
3. **RAM wipe — DEFERRED by owner decision (2026-12-14).** Later
   kernels may offer native mechanisms (init-on-free/zeroing,
   secure free-page apparatus); evaluate those before porting
   the 3.4 marker/IMEM design. Kern runs without wipe meanwhile
   (wipe_arm sysfs absent = no-op, by design).
4. **Config/build integration — DONE 2026-12-16.**  The full config
   snapshot now lives in kern-nexus
   `components/linux/profiles/hammerhead-mainline.config`; kern-nexus
   `scripts/build-kernel-mainline.sh` builds the mainline tree (default
   `../android-nexus/linux`, override `KERNEL_MAINLINE_TREE`), and
   `scripts/build-image-bare.sh --dev --kernel mainline` /
   `scripts/build-all.sh --kernel mainline` build a separate
   `kern-nexus-bare-mainline-dev.img` without touching 3.4 images.
   Mainline `bootimg` cmdline override (`ttyMSM0` + earlycon) and
   `gen_init_cpio.c` from the selected tree are fixed.  Ownership split
   documented in `docs/k1-nexus-split.md`.
5. **Storage**: clean ro-mount test of cache partition on mainline
   (ext2 format path in bare init).
6. Reboot-loop reliability: ≥3 consecutive boots (boot1-flake
   suggests a probe race beyond console — watch `initcall_debug`
   if it recurs). mmc1 SDIO (Wi-Fi card) probed OK in boot5/6 logs.

**CAMSS probe gate PASSED (2026-12-14):** RFC series rebased to
6.16 (commits `ae4f36c` resources, `cf423d2` subdev conditionals,
`365c735` DMA-contig, `2a3b484` DTS node, `20b8a22` binding,
`40275ac` hammerhead enable; CCI was already upstream). Boot
registers full pipeline: csiphy0-2, csid0-3, ispif0-3,
vfe0/vfe1 RDI lines (`/dev/media0`, 17 subdevs), no dmesg errors.
Next: IMX179 V4L2 sensor driver (tables from
`kern-nexus/components/camera/imx179_regs.h`, shipped binned
1640×1232 mode first) + hammerhead camera endpoints, then
probe-only gate (sensor ID over CCI), then stream/QR gate
against the 30 cm rig.

## K2 camera investigation started (2026-12-14)

Test rig: device affixed in front of a white paper with an 8×8 cm
QR code at 30 cm distance (operator setup) — for the later
stream/QR gate; sensor-probe gate precedes it.

**camd data-flow trace (host-side, `components/camera/camd.c`):**
shipped mode is `CAMIF_RAW` (argv[7]="2", binned 1640×1232):
CSID raw Bayer → ISP demosaics to NV12 → camd dequeues ISP
buffers (`VIDIOC_DQBUF` on isp_fd), copies Y plane row-wise
(sensor window crop), box-averages + rotates in userspace into
`latest_y` for QR/entropy. CPP is fed a per-frame chromatrix
(`cpp_send_chromatrix`, input = next ISP buffer) and its
frame-done events are drained, but **CPP output pixels are never
consumed by camd** — CPP is not needed for QR/entropy pixels,
only for the 3.4 kernel's buffer-divert lifecycle. A mainline
V4L2/CAMSS path (vb2 buffer cycling, no divert) should not need
CPP at all; camd's userspace downscale/rotate/AE/AF logic carries
over. Sensor tables: `imx179_regs.h` (CAF) is the source for a
new IMX179 V4L2 driver.

**CAMSS-8974 prior art:** RFC series (Luca Weiss / Matti
Lehtimäki, May 2022, 14 patches, +801 lines) adds
`CAMSS_8x74` (treats 8x74 like 8x16 for VFE/CSID/CSIPHY ops,
8x96-like resource counts), CCI compatible + DTS nodes, CAMSS
DTS node, FP2 OV8865 example. Final patch is the known hack:
drop `IOMMU_DMA` dependency, `DMA_SG → DMA_CONTIG` in
camss-video (photo worked but offset/weird without it). Series
author notes it works (picture from sensor on FP2) except for
that hack; reviewers suggested conditional SG/CONTIG via
`device_iommu_mapped()`. No CAMSS-8974 in 6.16 upstream or
msm8974-mainline branches found so far.

**Proposed K2 sequence** (per `docs/camera-porting.md` gates):
1. Rebase RFC patches 1–12+14 onto `hammerhead/6.16` (skip FP2
   DTS; modernize binding YAML to 6.16 style), compile-only.
2. IMX179 V4L2 sensor driver from CAF tables + hammerhead DTS
   camera endpoints (from 3.4 `msm8974-hammerhead-camera.dtsi`:
   CCI0, GPIOs, regulators pm8941_l3 etc.).
3. Device gate A: probe-only boot — CCI/I2C sensor ID read,
   clean power cycling (rig QR not needed yet).
4. Device gate B: single-frame/stream capture via V4L2 →
   camd V4L2 backend (replace camera_v2 ioctls; keep AE/AF +
   box-average; vb2 mmap buffers, no ION/CPP) → QR scan gate
   against the 30 cm rig.
5. Hardening: buffer ownership explicitly (no fixed hold-ring),
   teardown idempotence, stream restart stress. Front camera
   deferred (known-unsafe on 3.4).

Artifacts: `build/boot-k1-rescue{,3,4,5,6}.img` (disk, gitignored),
UART logs in `/tmp/opencode/k1/uart-boot*.log` (tmpfs — copy salient
logs into `docs/` if needed before reboot).

## Addendum: NFC driver + kern binary on mainline (2026-12-14 evening)

- **NFC transport**: ported downstream driver to
  `linux/drivers/nfc/bcm2079x.c` (commits `66354d1` driver,
  `99e2a03` DTS node on branch `hammerhead/6.16`, local unpushed).
  On device: `bcm2079x 3-0077: framed transport probed`,
  `/dev/bcm2079x` present; NCI CORE_RESET frame write → coherent
  6-byte response read (`10 60 00 02 00 01`, download-mode ready;
  full NCI sequence is kern userspace's job). Chip-level PASS.
- **Brightness behaviour differs on mainline (operator-reported):**
  kern default 50% reads dim, slider low end (10% floor) reads as
  off. Cause: 3.4 kern writes both lm3630 backlight-class and mdss
  LED-classdev paths (panel commit reapplies LED level; mdss LED
  mapping keeps low values visible), while mainline lm3630a has
  only the class path with linear current mapping — 25/255 is
  below visible threshold. Also found: `bsp_display_backlight_off`
  was LED-path-only (no-op on mainline, screensaver never blanked);
  fixed with class-path-0 fallback when LED path absent
  (kern-nexus `f2353ca`). Brightness floor applied at owner
  request (`48a30b8`): nonzero percentages floor at 1/4 full
  scale on the mainline class path only, so the 10% slider
  minimum can no longer read as off; intentional class-0 off
  unaffected.
  **Verified fixed on device (boot-kern-mainline5):** slider
  tracks min→max, colors correct. Commit `87e22d2` bundles the
  sqrt curve (50% now reads like old-kernel 50%) and the
  MSMFB-gated flush copy (no R/B swap on mainline fbdev, whose
  XRGB8888 already matches LVGL; swap retained for 3.4 mdss).
  **Root cause of "any adjustment turns it off" found on device:**
  `backlight_file()` returned a shared static buffer — calling it
  for `max_brightness` then `brightness` aliased the two paths,
  so "maximum" read back the *current* brightness and every
  slider event multiplied the level down to off (masked on 3.4
  by the separate LED-path write). Fixed with caller buffers
  (`ad4de19`); operator-verified: slider now tracks min→max
  correctly on mainline (2026-12-14, boot14 kerntest).
- **Kern-level NFC PASS (2026-12-14, operator-confirmed):** kerntest
  SeedKeeper **Identify Card** flow completed against the attached
  card on mainline. UART log: firmware-download frames
  (`gid=f`), core reset/session (`gid=0/1`, rc=0), RF discovery
  (`gid=1 oid=3`), then `kern-nexus seedkeeper: tag active`.
  Full stack proven: ported framed-transport driver → kern
  NCI bring-up (fw download included) → ISO-DEP/APDU → applet.
- **Kern binary (bare, `KERN_BARE_INIT=ON`) on 6.16**: first as
  PID1 it died exitcode 4 despite fb0-wait fix — cause turned out
  to be *earlier* than display: `entropy_pool_init` aborts
  (`[SIM] FATAL: short read from entropy source … ENODEV`) because
  mainline `/dev/hwrng` is a dead misc node (`qcom,prng` has
  `hwrng_support=false`; `CRYPTO_DEV_QCOM_RNG=m` not loaded).
  Diagnostic workaround: rescue launcher unlinks `/dev/hwrng` so
  kern's stub falls through to `/dev/urandom`. **Production
  entropy strategy on mainline is an open kern-owner decision**
  (stub currently refuses weaker sources by design; CRNG seeding
  completed at ~36–84 s in tests via jitter).
- **Kerntest run (rescue shell, `/bin/kerntest`)**: passed
  entropy (urandom fallback), `Display initialized successfully`,
  `kern-nexus camera: launched in-process camd`, then UI loop
  alive — **operator confirmed screen shows kern UI and touch
  responds**. camd child failure (no camera_v2) is logged
  separately and does not kill kern (K2 scope). Operator also
  confirmed kern's long-press-power **power-off menu works** on
  mainline (by-name pwrkey poll + `reboot(RB_POWER_OFF)` clean
  shutdown, 2026-12-14).
- Kern BSP fallbacks committed on kern-nexus branch
  `mainline-k1` (`a050f6e`, local unpushed): ttyMSM0 retry,
  fb0 wait, input-by-name, backlight/power fallbacks, MSMFB-absent
  pan path. 3.4 default build unchanged.
- Camera bring-up plan for K2: see `docs/camera-porting.md`
  (smallest proven capture path, explicit buffer ownership,
  CPP only if proven necessary, staged gates).

## K2 camera gate 1: mainline capture + QR decode (2026-12-14)

- **IMX179 probes at I2C 0x10 on mainline** (3.4 uses 0x20).
  Chip ID is 16-bit `0x8179` across regs 0x0002/0x0003 (mask
  0xfff). Address strap sampling differs by kernel power
  timing; 0x10 is stable across boots here. Everything else
  in the power/clock path verified at parity with 3.4 while
  hunting this (MCLK 19.2 MHz measured toggling at the pad,
  rails/GPIOs debugfs-identical, CCI works for EEPROM/
  actuator, front MT9M114B control test ACKs with ID 0x2481).
- **Pipeline**: sensor (SBGGR10 1640x1232 binned) -> csiphy0
  -> csid0 -> ispif0 -> vfe0_rdi0 -> /dev/video0. Video node
  format must be `pBAA` (SBGGR10P), not UYVY — `camss-video`
  `video_check_format()` returns -EPIPE on mismatch. Single
  path links must be enabled (enable-all EBUSYs).
- **Exposure/gain**: vendor tables already near-max
  (exp 2500, gain 0xe0). Analog gain tops out ~0xff (camd);
  255 saturates this scene, 224 is right. `s_stream` must
  re-write 0x0202-0x0205 directly (ctrl framework no-ops on
  unchanged values). Group-hold (0x0104) writes are camd's
  method for mid-stream changes; static first frame is fine
  without it.
- **AF**: DW9714 at 0x0c on CCI0; raw protocol is a 2-byte BE
  write of `(code<<4)` (mainline `dw9714.c` semantics),
  code 0 = infinity (2.5 m). Rig at 30 cm peaks near code
  896. Production path: add dw9714 DT node + driver, drive
  via `V4L2_CID_FOCUS_ABSOLUTE` (kern/camd port will reuse
  camd's normalized-sharpness sweep).
- **Gate result**: frame captured via vb2/MPLANE mmap,
  transferred bit-exact over a configfs ACM gadget
  (`/dev/ttyGS0` -> host `/dev/ttyACM0`; watch for ACM1 if
  ACM0 is held), debayered (MIPI RAW10 packing, stride
  2056), QR decoded with zxing-cpp:
  `{"label": "SingleKeyDemo", ... "wpkh([73c5da0a/84h/0h/0h]xpub6CatWdiZiodmUeTDp8LT5or8nmbKNcuyvz7WyksVFkKB4RHwCD3XyuvPEbvqAQY3rAPshWcMLoP2fMFMKHPJ4ZeZXYVUhLv1VMrjPC7PW6V/0/*)"}`.
- Test harness: `camtest` (static ARM binary, in
  `/tmp/opencode/k1/camtest.c`, injected into rescue
  ramdisk) — topology dump, single-path link enable, format
  propagation, AF sweep with sharpness metric.
- CCI0 currently at 400 kHz (diagnostic leftover, proven
  working for sensor/EEPROM/actuator); revert to 100 kHz
  with a verification boot when convenient.
- Commits (linux `hammerhead/6.16`, local unpushed): sensor
  driver + DT incl. 0x10 addressing (`def62546`), TEMP strip
  (`e0dd54d3`), rail cleanup (`2d91223f`), s_stream
  exposure/gain (`ca932a74`, `49adefeb`). CAMSS 8x74 base
  commits as before. Kern-nexus `mainline-k1` unchanged
  this round.
- camd reference for the mainline port: `../krux-nexus/cam/camd.c`
  (4982-line original; kern-nexus copy is a 4603-line port).
  Reusable: `af_sharpness()` center-weighted gradient score
  (krux camd.c:1756), AE loop with group-hold (0x0104)
  exposure/gain writes, brightness-normalized focus scoring.
  The 3.4 actuator ioctl path must be replaced on mainline
  by the dw9714 subdev (`V4L2_CID_FOCUS_ABSOLUTE`); add the
  dw9714 DT node under CCI0 for that.

## K2 steps 1-3: actuator, AE/AF loop, CCI 100 kHz (2026-12-14)

- **DW9714 actuator** on CCI0 at 0x0c (`dongwoon,dw9714`,
  vcc = pm8941_l17), `lens-focus` bound via
  `v4l2_async_register_subdev_sensor()`. Driver enabled
  (`CONFIG_VIDEO_DW9714=y` in kern build config; boot-time
  flips still live in the build `.config`, not yet folded
  into the tree defconfig).
- **400 kHz CCI breaks DW9714 transfers** (CCI queue-0
  timeouts, lens never moves) while the Sony sensor
  tolerates it. At 100 kHz dw9714 writes are clean and AF
  works. CCI0 reverted to 100 kHz (`8cddf015`).
- **AE loop ported** from krux camd (`ae_block.c` law:
  p95 level, exposure-first priority, damped factor) into
  the camtest harness, driven over V4L2 ctrls. Two
  raw-domain adaptations: target calibrated to **64**
  (camd's 180 is on ISP luma, not raw green), and finer
  gain steps (+0x08 above 0xC0; raw gain response near max
  is ~x2 per +0x18). Driver wraps exposure/gain writes in
  group hold (0x0104) like the vendor path. Converges to
  exp=0x9c8, gain~0xf5 on the rig.
- **AF sweep** via `V4L2_CID_FOCUS_ABSOLUTE`: coarse peak
  ~768 for the 30 cm rig (0 = infinity 2.5 m); fine metric
  peak is noise-prone — coarse frame at 768 decodes.
  Verified end-to-end: AE-converged exposure + subdev AF
  frame decodes the rig QR (SingleKeyDemo payload) at
  100 kHz CCI. Frame transfer for gates: configfs ACM
  gadget + framed send (`stty raw` both ends / magic sync;
  watch for stale `/dev/ttyGS0` regular-file shadowing and
  ACM0->ACM1 renumbering).
- Remaining TEMP bits: none in DTS/driver (shotgun rails,
  avdd33 test node, sense-gpios all reverted/removed).
  `camtest` harness remains in `/tmp/opencode/k1/` (source
  also saved in `scripts/camtest.c` of this repo).

### K2 gate: full-res decode (camss77/78)

- **Per-mode link frequency** (`f4502b9e`, fix `caa71355`):
  menu {650 MHz full, 151.5 MHz binned} from camd pixel
  clocks (260 MHz/60.6 MHz x 10 bpp / 4 lanes);
  `v4l2_ctrl_new_int_menu` args are (max, def) — an early
  (0,1) slip failed probe with -ERANGE and took the whole
  media device down with it. The old single 360 MHz
  placeholder made full-res HS lock flaky (STREAMON ok,
  no frames, DQBUF wedge — camss75 SysRq-t stack).
  **Superseded 2026‑12‑16 by the proper PLL-derived 323.2 MHz
  value (same for both modes); both modes re-verified on
  mainline101.**
- **Full-res streaming is reliable** with correct link
  freq: 8-frame burst + streamoff/streamon cycle OK
  (camss77; cycle grab raced once, STREAMON itself fine).
  camtest video fd is now O_NONBLOCK.
- **Focus code 896 was wrong.** Full-res frames at 768/
  896/1023 are bit-identical in sharpness (lens at end
  stop >= ~700) and badly defocused; binned mode masked
  the error. A `sweepfull` camtest mode (one frame per
  code 0..1023) shows a sharp peak at **512** for the
  30 cm rig (gradient 9.5 vs 3.3 at 768+; 384: 6.7,
  640: 4.5). `frame78-f512.raw` **decodes the rig QR at
  full resolution** (SingleKeyDemo payload) with plain
  green-channel + stretch processing. camd's AF sweep
  must therefore search the full 0..~700 range, not
  assume neighbouring defaults.
- Transfer pitfall (again): `stty raw` on device
  ttyGS0 must be re-applied **every boot** before framed
  sends; without it ONLCR expansion corrupts payloads
  (~+8 KB per 10 MB frame). Verify extracted length
  per frame.
- hwrng re-verified on camss78 (distinct bytes per read
  after `mknod c 10 183`; devtmpfs node still races in
  rescue — kern PID1 behaviour still to verify).
- Remaining: STREAMON hard-hang still not root-caused
  (camss77/78 ran clean; dw9714 pre-stream timeout storm
  ~50 writes at 110 ms cadence still seen, harmless so
  far).

### camd mainline backend (K2, camss79–kern-mainline8)

- **3.4 workaround retired (#3):** with the kernel hwrng
  fixes, `/dev/hwrng` works under kern PID1 (devtmpfs order
  fine; bare shell `status` shows present; pool init past
  entropy init with no FATAL). The bring-up `unlink("/dev/hwrng")`
  in bare_init is removed; the stub's hw_random→hwrng→urandom
  order now actually uses hardware RNG on mainline. (The
  random file kern persists in /data/kern/nvs is
  `efuse_hmac.key`, generated via esp_random at provisioning;
  the legacy `urandom.seed` is unlinked at first entropy use
  and excluded in device_verify.)
- **Backend seam:** new `components/camera/camd_ml.{c,h}`
  (separate TU, system V4L2/media UAPI) behind
  `CAMD_MAINLINE`; camd.c's 3.4 transport untouched when the
  define is absent. CMake option `KERN_CAM_MAINLINE`
  (default OFF) + `build-camd.sh CAMD_MAINLINE=1`.
  Mainline = camtest's proven recipe (single-path links
  imx179→csiphy0→csid0→ispif0→vfe0_rdi0, SBGGR10,
  SBGGR10P video node, MMAP x8). RAW10 is unpacked to 8-bit
  Bayer staging (stride == width) — the layout camd's
  CAMIF_RAW demosaic/downscale expects. Exposure/gain via
  sensor ctrls (driver group-hold); VTS is a no-op (no
  VBLANK ctrl yet); focus via dw9714 subdev
  FOCUS_ABSOLUTE, step→code = 169 + step*9 (vendor HAL
  convention), lens opened lazily on first move during
  streaming (pre-stream opens storm the CCI against the
  unpowered chip). Server-thread handshake replaced by an
  immediate `server_ready`; quiesce = STREAMOFF + exit.
  Mode forced to binned CAMIF_RAW (1640x1232 → published
  720x960) regardless of persist state; full-res RAW is a
  later switch.
- **Header trap:** the kern build's simulator stub
  `esp_idf_stubs/include/linux/videodev2.h` shadows the
  system UAPI header for every TU. camd_ml.c includes the
  system media/videodev2 headers by absolute path and
  defines the subdev-format structs locally (byte-identical
  to the 6.16 UAPI), because v4l2-subdev.h → v4l2-mediabus.h
  → <linux/videodev2.h> re-resolves to the stub.
- **Verified:** standalone camd-ml in rescue publishes via
  SHM + frame socket (720x960, seq advancing); in kern
  (boot-kern-mainline8, dev build: autostart+shell+verbose)
  the parent consumes frames at ~19 fps with AE/AF running
  (bare shell `shm`: fresh pub_age, sweeping=1). Preview
  visual + QR scan: operator to confirm.
- **bare-sh reboot:** `reboot bootloader` (and new alias
  `reboot -f`) now also writes BCB "bootloader" to misc
  (mmcblk0p15) before RESTART2 — the RESTART2 reason alone
  landed in Android on mainline; BCB is the reliable LK
  fastboot entry. Dev builds (autostart) remain the test
  vehicle: no Vol+ gate, no gate-timeout reboot.
- Remaining: STREAMON hard-hang root cause (#1, camtest
  staticfull era; camd-ml/camss81 ran clean — lens-open
  deferral may already mitigate); kern PID1 `/dev/hwrng`
  done above; full-res mode switch in camd; front camera;
  EEPROM last.

## Top-line artifact: ROOT CAUSE FOUND + FIXED (2026-12-15)

The 1px-tall, 69px-wide garbage segment at framebuffer row 0 was
**camd's own stdout written into /dev/fb0**. PID1 (bare_init) uses
/dev/fb0 as its stdout for early boot logging; `kern_camera_launch`
forked/exec'd the camd child without touching stdio, so every camd
`printf` (e.g. `[client] GOT A FRAME: index=3 ...`) landed as raw
bytes sequentially in fb memory starting at byte 1576 (the child's
cumulative log output). Probe18 confirmed the literal log text
packed in row 0; probe19 confirmed only PID1 maps fb0 and, after
the fix, row 0 reads clean opaque black (`000000ff`/pixel).

Fix (kern-nexus `d34fbb1`): in the child between fork and exec,
open `/dev/console` and dup2 it onto fds 1/2. All the earlier
fbcon/deferred-shadow theories were wrong (artifact persisted
with `CONFIG_FRAMEBUFFER_CONSOLE=n` and fbcon unbound, and
flush-side zeroing never stuck because the child kept writing).
The speculative BSP row-0 guards (flush memset, panel-commit
shadow pwrite, startup shadow zeroing) were removed; only
`unbind_fbcon()` remains, as a no-op-on-mainline hygiene measure
so kernel printk cannot draw behind the kern UI on 3.4.

Cleanup in the same round (all local, unpushed):

- kern-nexus `1998d1e`: remove kmsg diagnostic logging from
  camd.c/camd_ml.c/app_video_camera.c (helpers + calls +
  camd_ml timing accumulators). NOTE: during removal the
  `shm_attach()` call in `camera_thread` was briefly deleted
  with its log line — caught in diff review and restored as
  `(void)shm_attach();`.
- kern submodule `84de756` (bumped by `1998d1e`): same cleanup
  in scanner_engine.c/capture_entropy.c/camera_pipeline.c.
- kern-nexus `cecefe4`: bare_init busybox setsid+TIOCSCTTY
  attempt + probe relaunch skip-clear (diagnostic aid; the
  `/probe` binary itself is no longer shipped in the ramdisk).

Verified: boot-kern-mainline60 (probe19 build) row 0 clean;
boot-kern-mainline61 (final, no /probe in ramdisk) boots to kern
UI, autostart camd streams full-res 3280x2464 (GOT A FRAME
seq→399+), bare `status` shows `/dev/hwrng present`,
`/dev/fb0 present`, `/dev/video0 present`. Images in
`build/boot-kern-mainline{60,61}.img`. Device left running
mainline61 (camera streaming via autostart).

Remaining big-ticket item unchanged: intermittent STREAMON
hard hang (#1) — needs a captured stack trace.

## STREAMON hang investigation (2026-12-15, in progress)

Goal: reproduce the intermittent hard hang at stream start and
capture a kernel stack of the blocked thread. Previous evidence
(logs `uart-camss65/66/67/68/73/74.log` in `/tmp/opencode/k1/`):
wedged boots show the identical signature — sensor `mclk rate`
print, then one `dw9714 0-000c: I2C write fail` following a
`master 0 queue 0 timeout` CCI error ~10 ms later, then silence
(camtest never returns; shell was in foreground in that era so
no mid-hang inspection was possible). camss68 SysRq-w printed
only its header, no task dump at all.

### Timeline correlation (linux `hammerhead/6.16` commits)

| Boot | Kernel | Result |
|---|---|---|
| camss65 (12‑14 23:57) | ~`a908a709`, **without** `94f3e1d1` | WEDGED |
| camss66 (12‑15 00:06) | `94f3e1d1` camss‑video PM resume/get in `video_start_streaming` | ok |
| camss67/68 (00:11/00:21) | +`c3ca9b33` scoped CAMSS `pm_runtime_get` in sensor `s_power` | WEDGED |
| camss69–72 | revert `b3707ed8` of `c3ca9b33` | ok (per summary) |
| camss73 (08:25) | `2b6f4793` (revert + hwrng commits), **pre‑GDSC** | WEDGED |
| camss74 (08:34) | +`5847ab1f` CCI `power-domains = <&mmcc CAMSS_VFE_GDSC>` | ok |
| camss78–81, kern‑mainline44–61 | HEAD `caa71355` | ok |

`c3ca9b33` explains 67/68 (already reverted). 65 lacked the
camss‑video PM resume. 73 is the unexplained residue — same
signature on a kernel without either known‑bad change, only
missing the CCI GDSC ref.

### Code facts established

- All CCI waits are bounded (`CCI_TIMEOUT` = 100 ms in
  `i2c-qcom-cci.c`: run‑queue, reset, halt). A CCI timeout path
  does `cci_reset()` + `cci_init()` and returns `-ETIMEDOUT` —
  bounded, cannot hang by itself. The wedge must be downstream
  (pipeline power‑on ordering, dw9714 runtime resume, or a
  DQBUF/poll that never completes).
- `video_start_streaming` order: `pm_runtime_resume_and_get(CAMSS)`
  → `video_device_pipeline_alloc_start` (subdev `s_power` walk)
  → `s_stream` walk sink‑ward. Sensor `s_power` ends with the
  `mclk rate` print; dw9714 (`vcm_gpio` rail from sensor
  `s_power`, plus its own `pm8941_l17` regulator in resume)
  writes via CCI queue 0 — same master as the sensor.
- dw9714 resume/suspend loops are bounded by `current_val`;
  `current_val` is updated *before* the I2C write in
  `dw9714_t_focus_vcm`, so failed focus writes still leave a
  large `current_val` whose suspend ramp produces the long
  110 ms‑period `queue 0 timeout` spam seen after camtest exits
  (harmless, bounded — 57–64 writes).
- No `CONFIG_DETECT_HUNG_TASK`/softlockup in kern config;
  `CONFIG_STACKTRACE=y`, so `/proc/<pid>/stack` works for a
  D‑state task while the rescue shell stays responsive.
- No unbounded polls in gen1 CSIPHY/CSID sources.

### Reproduction harness

`/tmp/opencode/k1/bootloop.py <iter> <mode> [img]` — one
iteration: BREAK+b → Android → wait `sys.boot_completed=1`
(added after an iter raced boot and `adb reboot bootloader`
no‑oped) → fastboot boot rescue img → wait `~ #` → run
`/camtest <mode>` in background → after 45 s (150 s sweepfull)
if still in `/proc`, dump `stat`/`wchan`/`stack` for every
D‑state task → tail camtest.log. UART capture must be running
separately (`cat /dev/ttyUSB0 >> uart-streamon1.log`, restart
it when it times out — it died silently once at 2400 s).
Recovery from rescue shell: `echo b > /proc/sysrq-trigger`
(serial BREAK+b was lost once; shell sysrq‑trigger worked).

### Results so far (2026‑12‑15 afternoon)

| Configuration | Runs | Result |
|---|---|---|
| HEAD `caa71355` + current camtest, in‑boot loop | 1 boot × 8 `staticfull` | all rc=0 |
| HEAD + current camtest, first‑boot | 3× `staticfull` + 1× `sweepfull` | all rc=0 |
| `2b6f4793` (pre‑GDSC) + current camtest | 3× `staticfull` boots | all rc=0 |
| `2b6f4793` + camss73 ramdisk/camtest (extracted from `build/boot-k1-camss73.img`) | 5× `staticfull` boots (`old73‑1/2/3`, `old73d8` launch@~14 s, `old73d29` launch@~36 s) | all rc=0 |

So the wedge does **not** reproduce with: current kernel,
pre‑GDSC kernel, pre‑GDSC kernel + era camtest, or varied
launch timing (ours @7 s vs historical @14–36 s). Only untested
historical variable: era kernel **config**
(`CONFIG_FRAMEBUFFER_CONSOLE=y`; all A/B builds used the
current root config) — judged very unlikely (fbcon printk
cannot block STREAMON for 300 s; unrelated printks kept
appearing in wedged logs, so the console was alive).

**Conclusion (2026‑12‑15):** trigger not reproducible; it was
removed by the intervening changes between camss73 and HEAD
(`94f3e1d1` camss‑video PM resume, `b3707ed8` revert of the
scoped‑PM experiment, `5847ab1f` CCI GDSC ref, camtest lens
sequencing). The exact single mechanism behind the camss73
residue wedge remains unproven — no stack was ever captured.
bootloop.py is kept as the regression harness if it recurs.
Total clean STREAMONs this investigation: 7 first‑boot runs on
HEAD (incl. sweepfull), 8 in‑boot cycles, 3 pre‑GDSC boots,
5 historical‑combo boots — plus kern autostart streamons
(mainline44–61, all clean).

Artifacts: old kernel built in git worktree
`/tmp/opencode/linux-old` @`2b6f4793`, objects in
`/tmp/opencode/k1-ko-old`, image `/tmp/opencode/k1/boot-k1-camss82old.img`
(current camtest) and `boot-k1-camss83old73.img` (camss73
ramdisk, `/tmp/opencode/old73/`). NOTE: `/tmp` is a 7.8 GB
tmpfs — it filled to 96% during the A/B build; redundant
`/tmp/opencode/k1/boot-k1-camss*.img` were deleted (kept
camss74/81; copies of all camss images remain in `build/`).

### Next steps (only if the hang recurs)

1. Bootloop any wedging configuration until the D‑state stack
   dump fires; root‑cause from the stack (suspects: CCI reset
   recovery, dw9714 resume under pipeline power‑on, genpd GDSC
   toggling).
2. Optional last historical variable: era config (`FBCON=y`)
   rebuild of `2b6f4793` + `old73` combo.
3. Otherwise do not chase further without a reproduction.
   Device restored to `boot-kern-mainline61.img` after the loop.

## Remaining work (2026‑12‑15)

State recap: kern on mainline 6.16 is functional — UI, touch,
display, backlight curve/floor, hwrng under PID1, rear camera
preview/AE/AF/QR at full res via `camd_ml`, stream stop/start in
kern. Top‑line artifact fixed (camd child stdout → /dev/console,
kern‑nexus `d34fbb1`). STREAMON hang closed as not reproducible
(see above). All branches local/unpushed: `linux`
`hammerhead/6.16`, kern‑nexus `mainline-k1`, kern submodule
`mainline-k1` (created 2026‑12‑16; kern `master` restored to
`e4735f4`, the pre‑mainline state pinned by kern‑nexus master.
To build mainline: `git -C kern checkout mainline-k1`.)

### Priority order (items 1–5 started 2026‑12‑15)

1. **Busybox spawn death in bare shell. SOLVED 2026‑12‑15**
   (kern‑nexus `f548555`, mainline66). Root cause: the
   `dup2(x, x)` trap — when the transport fd lands on 0
   (`open_serial` uses `O_CLOEXEC`, PID1's stdin slot is free),
   `dup2(0,0)` is a no-op that keeps `FD_CLOEXEC`, so exec
   closed stdin and busybox exited on EOF right after its
   prompt. Proven with probe binaries shipped as `/bin/sh`
   (fd0 closed at entry, fd1/fd2 = tty; wrapped busybox exited
   0 on bogus stdin). Fix: clear `FD_CLOEXEC` on 0/1/2 after
   dup2 in `shell_busybox` child, plus sane‑termios preset and
   restore‑after‑wait. Verified: interactive busybox
   (echo/uname/loops/pipelines), `dd|md5sum`, gzip+base64
   streaming, and `screen-grab.py` end‑to‑end (fb page0 PNG).
   NOTE for future debugging: probes that read the tty must
   be the *only* reader — a second reader (capture `cat`)
   steals bytes mid‑`select` and blocks the other reader.
2. **`cycle2 DQBUF fail` after second STREAMON (camtest).
   SOLVED 2026‑12‑15 — camtest‑side, kernel innocent.**
   `staticfull` streamon2 returned 0 but no frame arrived.
   Cause: vb2 STREAMOFF drops buffers from the queued state
   and camtest never re‑queued before the second DQBUF (its
   "DQBUF fail" message actually fired on poll timeout).
   Fix in `scripts/camtest.c`: requeue all buffers after
   STREAMON2, report poll/DQBUF errnos separately. Verified
   2/2 boots: `saved /frame-c2.raw used=10112256`. Kern's
   camd_ml already redoes REQBUFS/QBUF on open, consistent
   with its stop/start cycling having always worked.
3. **Intermittent early‑boot stall. Investigated 2026‑12‑15 —
   not reproduced.** Mined kernel timestamps across ~15
   mainline boots (uart‑streamon1/c2/busybox logs): early‑boot
   gaps are deterministic, not intermittent — fb0 register
   ~3.4 s → deferred‑probe retry spam ~12.2 s (temp‑alarm +
   CoreSight etf/funnel/tpiu/replicator/etr, permanently
   deferred "reason unknown") → regulator disabling
   (l6/l7/l13/l21/l24) at exactly 32.05 s in every boot.
   No extra ~2.1 s stall observed. The boot1‑era stall was
   most likely the deferred‑serial‑probe race already fixed
   by PID1's wait‑for‑tty. Closed unless it recurs.
4. **OIS identification (CCI0 @0x24). SOLVED 2026‑12‑16:
   OnSemi LC898111A.** Read on-device via `/dev/i2c-0`
   (busybox i2ctransfer) during the boot camera-stream window
   (sensor powered): module EEPROM at 0x50 reg 0x0700 =
   **0x01** (3.4 `msm_ois.c`: 0x01 = OnSemi LS898111A;
   0x02/0x05 = Rohm BU24205).  Confirmed OIS chip at 0x24
   acks/reads (reg 0x027F = 0xAC, reg 0x6024 = 0x00).  The
   3.4 `lgit_ois_onsemi.c` (~3k lines, firmware/calibration
   tables) is the reference for any future OIS driver; kern
   scanning does not require OIS.  (Note: 0x10 on CCI0 is the
   IMX179 itself on mainline; EEPROM 0x0900 reads 0x0096.)
5. **Full‑res `link_freq` computation. SOLVED 2026‑12‑16.**
   Computed from the IMX179 clock tree/datasheet: single PLL
   shared by readout and MIPI output, MCLK 19.2 MHz,
   PLL_MPY=0x0ca (202), PREPLLCK_DIV=6, OPSYCK_DIV=1,
   OPPXCK_DIV=5, 4 lanes, 10 bpp →
   PLL = 19.2 × 202 / 6 = 646.4 MHz per‑lane bit rate,
   V4L2 link_freq (D‑PHY clock, bit rate/2) = **323.2 MHz**.
   The binned overlay only changes crop/output/timing, not the
   PLL, so both modes use the same 323.2 MHz.  Driver now
   derives `IMX179_LINK_FREQ` from the PLL constants and exposes
   a single‑entry read‑only menu; both DT endpoints updated to
   `<323200000>`.  Re‑verified on mainline101: binned 1640×1232
   and full 3280×2464 both stream cleanly (400 frames, no HS
   lock failures).
6. **EEPROM node (at24-class, CCI0 @0x50). SOLVED 2026‑12‑16.**
   On-device size probe shows 8 KiB: offsets `0x0000`/`0x2000`
   alias while `0x1000` reads `0xFF` → **AT24C64-class**
   (3.4 valid region `qcom,eeprom@a0` mem0
   `<0x900 0x0000 2 0 1 0>`, 16-bit addressing).  DT node
   `eeprom@50` = `atmel,24c64`, `read-only`, `pagesize = 32`,
   `vcc-supply = <&cam_power>`.  Module power was refactored
   out of the sensor driver into a `camera-power` platform
   driver/regulator (`sony,imx179-cam-power`) owning the
   MCLK/rails/GPIOs and sequence; sensor (`power-supply`) and
   EEPROM (`vcc-supply`) consume it, so at24 runtime PM powers
   the module on around reads and the refcount shares it with
   active streaming.  `CONFIG_EEPROM_AT24=y` (now in
   `msm8974-kern.config`).  Verified mainline105: probe logs
   `8192 byte 24c64 EEPROM, read-only`; idle reads via
   `/sys/bus/i2c/devices/0-0050/eeprom` and
   `/sys/bus/nvmem/devices/0-00501/nvmem` return the expected
   bytes (offset 0 `07 02 1a 02 ...`, `0x900` `00 96 7f c9 ...`);
   read during streaming also works without disturbing frames.

### Parked / later platform work

7. **GPU (a3xx).** Disabled for kern/fbdev (no‑IOMMU bind
   failure takes DRM down). Needed only for Android HWUI;
   revisit with the Android port.
8. **Android 17 / LineageOS 24 on Linux 7.3.y.** Feasibility
   established early (AOSP/LineageOS armv7 support real);
   not started — kern‑first parity comes first. Only the
   `android_vendor_lge` firmware files transfer from 3.4.
9. **NFC beyond chip level. TESTED / WORKS 2026-12-16**
    (user-confirmed on mainline, kern). BCM2079x framed
    transport + full NCI stack + SeedKeeper flows work.
10. **RAM‑wipe.** Deferred by decision; prefer kernel‑native
    mechanisms over porting the 3.4 path.
11. **Front camera driver (MT9M114B).** Parked 2026‑12‑15 by
    user decision (was priority #4). CCI1 @0x48, ACKs,
    power/clock verified by raw test; no driver yet. When
    resumed: mirror the IMX179 mainline pattern (probe ID
    0x2481, CCI1).

### Camera preview performance work (2026‑12‑15 evening, kern‑nexus `0b562fb`, kern `a060786`, linux `8c103c2`)

User‑reported on full‑res software pipeline: ~0.5 fps display,
~5 s lag, AE endless swings, AF slow/wrong, manual controls
unresponsive. Root causes found and addressed:

- **Busybox spawn fixed** (item 1, `f548555`): dup2(x,x)
  FD_CLOEXEC trap — see item 1.
- **Respawn death illusion:** camd idle‑quiesces ~30 s after
  spawn when no page is open (by design); parent keepalive
  chain (`A` frame‑socket requests) works when the page is
  open. STREAMON on respawn could abort the child on a
  transient CCI timeout → retries added in imx179 driver
  (reg writes) and camd_ml (STREAMON).
- **Binned preview mode:** sensor full‑res is 4× data; with
  no ISP/CPP the software path capped at 3.3 fps publish.
  Switched mainline to the 3.4 shipped binned mode
  (1640×1232 → published 720×960): publish 12.9 fps,
  downscale 176→44 ms. Rig QR verified decodable from a
  binned raw frame at best focus (code 512) host‑side, and
  on‑device after the stripe fix. Capture page crop made
  runtime‑sized for 720‑wide frames.
- **Green‑box striping:** at 1.71× fractional scale some row
  segments contain no green site and were skipped → dark
  stripe rows killing QR finding. Fall back to all‑channel
  average for those segments.
- **AE limit cycle:** sensor saturation cliff + LUT clamp
  made p95 bistable (pegged 240 across 3× exposure range,
  then crash through deadband). Soft‑shoulder LUT (asymptote
  240), saturation‑aware gentle exposure walk‑down (×0.85),
  fine gain steps near target, wider tolerance/lock bands.
  AE now converges and locks at steady framing; recovery
  from blockage takes a few seconds (gentle steps).
- **Duplicate frame processing:** parent re‑measured the
  same published frame ~5× (defeating AE frame‑count
  hysteresis, burning CPU) — now skipped by frame_seq.
- **AF metric:** sharpness on boxed 720p luma was noise‑flat
  (±0.2%); now computed on native‑res bounce‑buffer greens
  (mainline) with settle‑window score averaging (3 frames).
  AF range extended 45→72 steps for close focus (<30 cm;
  vendor macro bound code 565 not reached until ~30 cm).
  Scanner refocus now gated on AE lock (sweeps freeze AE).
- **Noise:** analog gain pinned high by the old bright‑branch
  order (exposure cut before gain); reverted to exposure‑first
  (gain‑first made the saturation cliff worse). Gain cap
  experiment (0xC0) reverted — it pegged AE dim in dark scenes.

Known remaining: display lag ~2 s perceived (publish is
fresh at ~13 fps; display‑side contend/claim cadence under
investigation), AF peak reliability at close range still
marginal (scores flat even on raw greens at expo‑held
sweeps), AE recovery from full blockage ~5–15 s.

### Housekeeping

- Push local branches when instructed (user decision).
- Intentional leftovers: bare_init probe skip‑clear in
  `relaunch` (`cecefe4`, harmless, `/probe` not shipped);
  verbose camd `printf` logging to console (now harmless
  post‑stdout‑fix, useful on UART).
- `/tmp` is a 7.8 GB tmpfs shared by kernel objects
  (`k1-ko`), kern build (`/tmp/kern-nexus`), boot images and
  logs — it filled to 96% once already; watch space before
  parallel builds, prune old `boot-k1-camss*.img` in
  `/tmp/opencode/k1` (copies remain in `build/`).

### Binned 1080×1080 1:1 pipeline + direct fb preview (mainline90‑92, 2026‑12‑16)

Screen (not paper) QR testing showed low-density animated QR worked
binned, medium-density static failed at 720×960; full-res 960×1280
eventually decoded UR high-density and animated (AF/exposure state
sensitive).  Chosen design: keep sensor in binned mode (fast) and
publish the centered **1080×1080** window 1:1 in sensor orientation —
no downscale, 1.7× pixels/module over 720×960, fits k_quirc 1280 max.

- camd (`bc4c93b`, `cfc21e7`): mainline binned window 1080×1080;
  fast path copies/demosaics center crop (green sites direct, R/B
  from 4 green neighbours) — **be careful: the first attempt (91)
  copied raw Bayer 1:1, causing checkerboard preview and sparse QR
  decode**.  No rotation in camd; display applies single 90° CW.
- kern BSP: `bsp_display_blit_l8_rot90cw()` paints 1080×1080 directly
  into fb0 (XRGB8888, stride 4352) centered vertically at y=420 —
  no LVGL conversion/scaling; scan UI stays in top/bottom 420 px
  bands.  Settings overlay pauses direct blit.
- kern scanner/capture (`21601d5`, `3f545d4`): preview_size=1080 on
  Nexus5 gray path; native square frames copied untouched and flagged;
  capture page rotates 90° CW + center-crops 800×800.
- AF settle is **time-based** (120 ms after each actuator move, then
  averaged frames) instead of 3 frames: the new pipeline runs ~40 fps
  and the old frame-count wait scored a moving VCM (wobble/wrong
  peaks).  Scanner refocus cooldown starts at task start (no immediate
  redundant full sweep on every Scan open).
- Result (mainline92): user verified all screen QR variants decode
  almost immediately (UR HD, UR MD animated, BBQr medium; BBQr HD
  not tested).  Persistent camera `mode` knob remains 0 (binned).

### AE/AF polish with the 40 fps 1080×1080 pipeline (mainline93‑100, 2026‑12‑16)

- Manual exposure hold and AE warmup made time-based (15 frames was
  only ~0.4 s at 40 fps; now 1500 ms / 300 ms) — `650b7a8`.
- Repoint AF responsiveness: scanner cooldown no longer starts at task
  start; prompt first refocus ~400 ms after page open (unless camd's
  own startup sweep just ran — cooldown starts from sweep completion).
  `app_video_is_sweeping()` exposed; scanner skips requests while
  sweeping and ignores AE-hold for ignored requests — `431aeb0`,
  `e44070f`, `8b0a598`, `150b1bd`.
- Far focus fix (`7d27453`): vendor actuator table starts at DAC 169
  (~2.5 m on this module); DAC 0 is sharp far focus. Mapping now
  step 0..89 → DAC 0..801 (9 codes/step), covers far + macro;
  slider maps full range. First flat sweep defaults to far (step 0)
  instead of edge noise peak. AF metric = squared green gradients
  over full visible 1080×1080 (old |d| sum was near-flat on far
  scenes); 100 ms settle + single frame → sweep ~3 s (`2a402a3`).
- AE dark-climb fix (`efc9fd1`): low-level responsiveness test used
  prev/10 (< level quantum), so real dark-scene increases were
  treated as covered-lens, shrinking/holding steps (~5 s climb);
  now threshold max(2, prev/16) and full ×1.5 dark step.
- Scanner refocus immediately after AE scene change (`cebd670`,
  `5f188c8`): `app_video_scene_generation()` bumped on AE apply;
  cooldown bypassed when it changes while decode fails, once AE
  re-locks. Far→near repoint now no dead delay; user confirmed
  "Excellent. fixed." (2026‑12‑16).


## Power audit, cleanup and kern-nexus integration (2026-12-16)

### Idle telemetry (mainline105, dark/locked screen, binned camd quiesced)

- **CPU load is negligible:** ~0.2–0.5 % in `/proc/stat` samples
  (100 Hz jiffies), loadavg 0.01, only PID1 + kernel threads.  Four
  CPUs online; cpuidle state `cpu-spc` holds ~99.7 % of time (state1
  time essentially equal to uptime; WFI only ~6 s of ~480 s).
- **No CPU frequency scaling on 6.16:** no `cpufreq/` sysfs entries.
  `CONFIG_ARM_QCOM_CPUFREQ_NVMEM` is off and the DTS has no
  krait-cc/HFPLL nodes or `operating-points-v2-krait-cpu` table.
  CPU/L2 clocks and rails are left at bootloader settings; the
  upstream Krait cpufreq series was never merged.  This is the main
  remaining power/CPU gap (the 3.4 `acpuclock-8974.c` has the HFPLL
  data/OPP reference).  No system suspend (`suspend_stats` success/fail
  both 0); no wakeup sources active.
- **Display was staying fully powered while dark:** after the 300 s
  session timeout the backlight class brightness was 0, but
  `fb0/blank` was still 0, `mdss` genpd was `active`, DSI rails had
  use_count 1, and MDP/AXI/DSI clocks were running (MDP 320 MHz, AXI
  400 MHz, DSI VCO 450 MHz / byte 112 MHz / pixel 150 MHz).  Writing
  `fb0/blank=4` cleanly powered the pipeline down: `mdss` genpd became
  `off-0`, display-subsystem suspended, DSI rails use_count 0, DSI
  byte/pixel clocks 0; unblank restored everything.  Thermal zones
  dropped ~1–2 °C in the first ~72 s after blanking (46–49 → 45–46 °C).
- **Other idle observations:** `venus0` GDSC is forced on by
  `PWRSTS_ON`; `oxili` stays on with child `oxilicx` off (no GPU
  driver attached); `mmss_axi`/`mdss_axi`/`mdss_ahb`/`vsync` clocks
  remain enabled after display suspend; USB gadget/ULPI clocks/rails
  stay on while USB is attached (bq24190 reports USB online/full, no
  charging current); max17048 exposes voltage/capacity only (no
  current/temp, status attribute reads garbage due to max17040 driver
  property handling).  Battery 4.1575 V / 86 %.

### Fixes and tree work

- **Mainline display blanking (kern-nexus `c7593bb`):**
  `bsp_display_backlight_off()` writes `fb0/blank=4` on the mainline
  backlight-class path; `bsp_display_backlight_on()` unblanks first.
  3.4's LED-class path is unchanged (FBIOBLANK powerdown breaks 3.4
  commits).
- **Cleanup with preservation:** temporary diagnostics removed from
  `app_video_camera.c` (`diagk` + profiling timers),
  `scanner_engine.c` (`diagk` + `/tmp/kern/decodeframe.raw` dump), and
  `camd.c` (ML frame seq log, flat-sweep prints, socket listen log).
  Preserved on `mainline-k1-diag` branches (outer `c7593bb`, kern
  `5f188c8`) and exported to
  `docs/patches/mainline-k1-diagnostics-{kern-nexus,kern}.patch`.
- **Dual-kernel build integration:** kern-nexus now has
  `scripts/build-kernel-mainline.sh`, tracked
  `components/linux/profiles/hammerhead-mainline.config`, and
  `build-image-bare.sh` / `build-all.sh --kernel mainline` (separate
  mainline dev image `kern-nexus-bare-mainline-dev.img`; release
  rejected until wipe exists).  Integrated mainline dev image built
  and booted on-device (ttyMSM0+earlycon, IMX179 + AT24 EEPROM probe,
  camd-ml streaming; no temporary diagnostic spam).
- **Ownership split:** see `docs/k1-nexus-split.md` — runtime/BSP,
  camera userspace, build glue and config live in kern-nexus; kernel
  tree/DTS/drivers remain here for the 7.3 port (`linux-7.3/` worktree,
  branch `hammerhead/7.3`).

### Next power / platform candidates

1. Port Krait CPUfreq/OPP to mainline (krait-cc + HFPLL msm8974 data +
   CPU/L2 OPP/voltage tables); substantial, upstream series unmerged.
2. Residual display clocks after blank (why `mdss_axi`/`vsync` stay
   enabled), and `oxili`/`venus0` GDSC always-on/leftover states.
3. USB gadget/ULPI power while USB attached; optional ACM opt-out.
4. Optional OIS driver (identified OnSemi LC898111A); front camera,
   RAM wipe / release mainline, Android 17 port remain parked.


## Linux 7.3 port boots and core K1 gates pass (2026-12-16)

- New worktree `linux-7.3/` on `hammerhead/7.3` from `v7.3.9`
  (`d88db0afbbce`), 25 commits on top: 13 K1 port commits + 12-patch
  MSM8974 IOMMU series (`e75450d14672`..`3956ab8476ce`)
  ("iommu: qcom_iommu: implement support for instances on MSM8974").
  MDSS reset (`727f9d672d28`) was already in 7.3.9.
- 7.3 dropped `drm/msm` no-IOMMU support (`eab7766c79fd`,
  `c94fc6d35685`); first 7.3 boot failed DRM bind with
  `no IOMMU, bailing out`.  Enabled `CONFIG_QCOM_IOMMU=y` (selects
  `IOMMU_IO_PGTABLE_LPAE`, `ARM_DMA_USE_IOMMU`,
  `IOMMU_DEFAULT_DMA_STRICT`) and applied the MSM8974 IOMMU series:
  MDP IOMMU group 0, DRM `msm 1.13.0`, `fb0: msmdrmfb`, bare fb0 ready.
- Config: 7.3 full snapshot now in kern-nexus
  `components/linux/profiles/hammerhead-mainline.config` (6.16 kept as
  `hammerhead-mainline-6.16.config`); build scripts default to
  `../android-nexus/linux-7.3`.
- Device test (`fastboot boot` integrated bare dev image, kernel
  `7.3.9-msm8974-00025-g3956ab8476ce`): display/screen-grab ok; hwrng
  two distinct reads; EEPROM 8 KiB nvmem read (first 32 bytes
  `07 02 1a 02 00 04 08 21 ...`); bcm2079x transport probed and
  `/dev/bcm2079x` present; Synaptics + gpio-keys nodes present; camtest
  `static` (1640x1232, 8 frames) and `staticfull` (3280x2464, 8 frames +
  STREAMOFF/STREAMON2 cycle) rc=0.  camd-ml logs binned streaming and
  idle-quiesces after ~30 s with no client.
- Remaining known item carried from 6.16: DW9714 CCI queue-0 timeout
  storm at probe/pre-stream (~50 writes at 110 ms cadence, harmless
  bounded) and on static lens writes; UI/touch/Scan preview after wake
  still operator-checkable.

- **Operator confirmation (2026-12-16):** power button, screen,
  screensaver, backlight off/on, NFC flow, and camera/UI preview all
  work on the 7.3 + qcom_iommu image.  The 7.3 bring-up gate is closed;
  next work is RAM wipe.


### `CONFIG_INIT_ON_FREE_DEFAULT_ON` test (2026-12-16)

- Enabled in the 7.3 profile, rebuilt and booted via `fastboot boot`:
  log shows `mem auto-init: ... heap free:on` and the clearing notice.
  Display/IOMMU, IMX179+EEPROM, NFC, hwrng, bare shell and camd-ml
  streaming all came up normally.
- Rough single-boot timing cost vs previous 7.3 boot: ~+0.3 s to bare
  PID 1 ready / fb0, ~+0.5 s to camd-ml streaming line.
- Kept as complementary runtime hardening; early-boot wipe is still
  needed because live PID1/kernel pages are never freed.


## Early-boot RAM wipe ported to 7.3 (2026-12-16)

- `linux-7.3` `hammerhead/7.3` head `30f2222ea755` adds
  `arch/arm/mach-qcom/wipe.c`, `include/linux/qcom_wipe.h`, Kconfig
  `QCOM_RAM_WIPE`/`QCOM_RAM_WIPE_ON_POWEROFF`, `mm_core_init()` early
  wipe hook, late poweroff hook, `reboot()` poweroff interception and
  `/sys/kernel/wipe/arm`; DTS reserves marker page `0x100f0000` and adds
  IMEM reboot-mode values; profile enables `SYSCON_REBOOT_MODE=y`,
  `QCOM_RAM_WIPE=y`, `QCOM_RAM_WIPE_ON_POWEROFF=y`.
- Wipe covers free lowmem/highmem memblock ranges + CMA areas, skipping
  no-map hardware regions.
- Device tests via `fastboot boot`:
  - `wipe=test:64`: reserved marker node logged, 64 MB wiped, continues
    boot normally.
  - `wipe=test`: 1875 MB wiped (free + 256 MiB CMA), continues boot.
  - Marker path: bare kern armed marker via sysfs; next boot without
    `wipe=` logged marker found, wiped 1875 MB, cleared BCB, powered
    off (`reboot: Power down`, bootloader showed PS_HOLD poweroff).
    USB reinsertion powered into 3.4 charger boot; marker was cleared,
    no loop.  Device ended powered off.
- Remaining checks: `poweroff` syscall intercept
  (`qcom_wipe_on_poweroff` -> reboot recovery), `wipe=verify`, and
  recovery-installed 7.3 release validation (no flashing).


## Wipe verify and poweroff-intercept validation (2026-12-16, follow-up)

- `linux-7.3` `hammerhead/7.3` head `88e46c8a64cc` adds the warm-reset
  fix for `qcom_wipe_on_poweroff()`.
- `wipe=verify`: 1875 MB wiped, `wipe: verification OK`, marker/BCB
  cleared, PS_HOLD poweroff.
- `poweroff` syscall interception: initial test wrote the marker and
  IMEM `0x77665502` but ARM's default `REBOOT_HARD` made PM8941 PON do
  a hard reset, so LK booted the normal partition (`reboot_by_key`).
  Setting `reboot_mode = REBOOT_WARM` before `kernel_restart("recovery")`
  matches 3.4's `PON_POWER_OFF_WARM_RESET`.
- Retest: bootloader showed `Power on reason 20011` /
  `reboot_mode restart reason = recovery`; recovery partition 3.4 wipe
  kernel consumed the marker (`1499 MB wiped`, BCB cleared), powered
  off via PS_HOLD.  USB insertion repowered into 3.4 charger/Android
  boot; marker was already cleared.
- Published clean image from `88e46c8a64cc`:
  `artifacts/kern-nexus-bare-mainline-dev.img` sha256
  `c6202850159c4fa90817ef113232d24f8028762323a1bf6462be5e8dde8c66c0`
  (`7.3.9-msm8974-00027-g88e46c8a64cc`).
- Still not exercised (no-flash rule): recovery-installed 7.3 second
  boot; mainline `--release` stays rejected.


## Recovery-flashed mainline wipe cycles + release image (2026-12-16)

- Owner authorized flashing recovery partition to finish validation.
  Backed up prior recovery partition via TWRP root to
  `kern-nexus/artifacts/recovery-3.4-backup.img` (sha256
  `0471e66579736d0e2b5f00ea925ff6b768b6074343a28e2164ec157e2e080f5c`,
  matches live partition).
- Mainline dev image flashed to recovery: LK warm reset to recovery,
  mainline recovery image found marker, **1875 MB wiped**, BCB cleared,
  PS_HOLD poweroff; full mainline-to-mainline cycle verified.
- Enabled mainline `--release` build (`scripts/build-image-bare.sh`,
  `scripts/build-all.sh`), built release image sha256
  `f5ea05cf2ec6b5cc045b6019d127585aff95c80ff912de8a2dd721ad8a6da200`,
  flashed to recovery, owner held Vol+ through the 8 s gate to start
  kern and confirmed poweroff; LK `Power on reason 20091` /
  `reboot_mode restart reason = recovery`; mainline release recovery
  image found marker, **1876 MB wiped**, BCB cleared, powered off
  (`Power down` 3.652 s).  USB insertion re-powered into 3.4 Android
  charger boot, marker cleared, no loop.  Device off; release image
  remains installed in recovery.
- Published `artifacts/kern-nexus-bare-mainline-release.img` and left
  `artifacts/kern-nexus-bare-mainline-dev.img` intact.


## Mainline battery charging indicator fix (2026-12-16)

- Report: battery level worked in kern but no charging state/icon on
  charger with 7.3.  Live sysfs showed `battery/status=Unknown`,
  `bq24190-charger/status=Full`, `constant_charge_voltage=4208000`,
  `f_chrg_stat=3` at 96% — mainline bq24190 had no battery/charger
  limits (4.208 V default -> early termination; 3.4 DTS used
  `ti,vbat-max-mv=4352` etc.).
- Fixed on `hammerhead/7.3`:
  - `e1e64996622a` max17040: pass `psy_cfg.fwnode` so DT
    `power-supplies` resolves and `battery/status` reflects supplier.
  - `0e62f0353a44` hammerhead DTS: `simple-battery` (4.352 V max charge,
    1.6 A charge, 256 mA precharge, 128 mA term, 3.5 V sys min),
    `monitored-battery` on bq24192 + max17048, `power-supplies = <&charger>`
    on max17048.
- Verified on mainline dev image: `bq24190-charger/status=Charging`,
  `charge_type=Fast`, `constant_charge_voltage=4352000`,
  `constant_charge_current=1600000`, `charge_term_current=128000`,
  `f_chrg_stat=2`; `battery/status=Charging` (supplier link works),
  capacity 95%, voltage 4.2625 V — kern's charge-icon criterion
  (`BSP_PMIC_CHG_CHARGING`) is now met.
- Rebuilt/published clean images (`7.3.9-msm8974-00029-g0e62f0353a44`):
  dev sha256 `656bd56df75454c43b6b5db3be8108ec0dc5074de7289af0dbeeac72907115f6`,
  release sha256 `3cceba7bd82fd48beaa70c787618ab594536198af79a91bf6e2aae0d0230f45c`;
  release flashed to recovery partition.


## Analyze Device / image fingerprint clarification (2026-12-16)

- Device logical hashes are header page + kernel + ramdisk without
  padding (not `.img` file SHA-256); raw partition rows are separate.
- `/kern_manifest` = kernel-section (`zImage-dtb`), kern binary, camera
  firmware digests.  UI `kern` 73fa903 moves Manifest (this ramdisk)
  near the top and adds Manifest firmware + logical note; build script
  `scripts/image-fingerprint.py` prints file/logical/kernel/manifest
  SHA-256 and 4 BIP39 words (matching Analyze Device).
- New artifacts: dev `221be77e...` (logical `d782c80f...`, words
  `fun flip discover summer`), release `003fc9c4...` (logical
  `f3f8aef7...`, words `soup beyond taxi blue`); release flashed to
  recovery; runtime `verify` matched recovery logical id `f3f8aef7`.


## Mainline CPP firmware exclusion / raw partition hash (2026-12-16)

- Mainline bare images no longer package `cpp_firmware_v1_2_0.fw` or
  include its manifest token (mainline camera is raw CAMSS/camd-ml; no
  CPP).  3.4 path unchanged.  `kern` 5a9a712 only shows Manifest
  firmware when present.
- Raw recovery partition hash cannot be derived from `.img`: fastboot
  leaves tail bytes unchanged (actual raw `2538a5e2...`; logical hash
  `71842fc8...` is deterministic and matches on-device recovery
  logical).  Rebuilt mainline dev `fea1a39e...` (logical `7b1f9cf3...`,
  words `unaware vicious smile melt`), release `e9d42b1f...` (logical
  `71842fc8...`, words `ship magnet call coconut`), flashed release to
  recovery; runtime verify matched.


## Single camd + manifest removal (2026-12-16)

- Mainline camd transport renamed `camd_v4l2.[ch]`, log prefix `[camd]`;
  build-camd emits `camd` for both kernels.
- `/kern_manifest` removed from bare/recovery images; Analyze Device and
  shell verify drop manifest/running-source fields (Device Fingerprint
  domain v4 unchanged).  Build fingerprint script prints only file/layout
  logical SHA + 4 BIP39 words.
- New images: dev `fbbf4882...` (logical `0c1a3ded...`, words `corn
  element remind robot`), release `655c4540...` (logical `66054b6f...`,
  words `object practice safe allow`); release flashed recovery; runtime
  verify matched `66054b6f` and camera logged `[camd] streaming`.


## Analyze Device cache/misc removal + boot reason (2026-12-16)

- Removed raw Cache/Misc hashes; added Boot reason from `/proc/cmdline`;
  Recovery label `Recovery (logical, not .img)`.  New dev `740626c2...`
  (logical `0df0422c...`, words `daughter analyst razor soldier`),
  release `5992b668...` (logical `0c012091...`, words `copy catch
  elevator wine`), release flashed recovery; verify boot_reason=fastboot.


## Boot label, misc/bootreason, Android boot.img fingerprint (2026-12-16)

- Boot logical row labelled `Boot (logical, not .img)`.
- Misc/devinfo and 3.4 source check: no bootloader partition identifier;
  boot signal is cmdline bootreason (persisted as Boot reason row).
- image-fingerprint.py verified on Android `ANDROID!` boot images;
  recommended to fingerprint ROM boot.img and compare Boot logical words.


- Rebuilt after Boot label: dev `d6de5e6a...` (logical `01e00d89...`,
  words `always accuse celery enable`), release `ddf6226f...` (logical
  `c82a017f...`, words `camera dizzy zebra boil`), release flashed
  recovery; dev verify boot_reason=fastboot, recovery `c82a017f`.


## BCB snapshot + boot hint (2026-12-16)

- bare_init saves pre-clear BCB to `/tmp/kern/bcb.bin`; device_verify
  parses command/wipe request and derives boot hint with cmdline
  bootreason. Fastboot boot test: BCB `bootloader`, bootreason
  `fastboot`, hint `fastboot`; dev `ad5cbac8...` (logical `2431aa56...`,
  words `move crystal force casual`), release `a73d92ee...` (logical
  `9220ff6d...`, words `embrace cable remain account`), release flashed
  recovery.
