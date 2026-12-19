# Hardening kern-nexus5: bootloader locking & modem neutering

**Date:** 2026-12-07 · **Scope:** LG Nexus 5 (`hammerhead`, MSM8974), custom
recovery image (TWRP-based kern payload and bare kern-as-PID1 variant),
device bootloader reports `SECURED DEVICE: 1`, `SIGNING - production`,
`SECURE BOOT - enabled`, `LOCK STATE - unlocked`.

**Evidence key.** **VERIFIED** = inspected on this host (artifact bytes,
kernel/LK source in tree or cloned, live `.config`). **INFERENCE** =
deduced from that evidence plus upstream LK lineage; not proven on a
hammerhead unit. Community/web sources are cited with URLs. Nothing was
flashed, built, or tested on a device for this report.

Artifacts inspected:

* `artifacts/hammerhead-m4b30z-factory-625c027b.zip` — `bootloader-hammerhead-hhz20h.img`
  (3,199,188 B), `radio-hammerhead-m8974a-2.0.50.2.30.img` (46,581,248 B),
  `image-hammerhead-m4b30z.zip` (`android-info.txt`, `boot.img`,
  `recovery.img`, `system.img`, `userdata.img`, `cache.img`).
* `artifacts/hammerhead-m4b30z-vendor.tar.xz` (223 entries).
* Kernel tree `linux/` (`airgap-cam-wipe`, 3.4 CAF), shipped configs
  `/tmp/kern-nexus/ko/.config` and `/tmp/kern-nexus/ko-bare/.config`.
* Upstream LK: `msm8916-mainline/lk2nd` shallow clone (Qualcomm LK lineage
  for MSM8974), files `app/aboot/aboot.c`, `include/target.h`,
  `target/msm8974/rules.mk`, `project/msm8974.mk`.

---

## Executive summary

1. **Do not lock the bootloader on delivered kern-nexus5 units (today).**
   On hammerhead the lock almost certainly buys no cryptographic
   verification of the `boot`/`recovery` images: the factory M4B30Z
   `boot.img`/`recovery.img` carry **no appended signature page** at all
   (VERIFIED, §A2), there is no `vbmeta`/`keystore` partition for Android
   Verified Boot (VERIFIED from the TWRP/Android fstab), and the
   MSM8974 upstream LK project defines neither `_SIGNED_KERNEL` nor
   `VERIFIED_BOOT` (VERIFIED in lk2nd source). Locking therefore does not
   turn our unsigned recovery into a verified-boot chain — it can at
   best be a speed-bump against casual fastboot flashing, at worst it
   triggers a userdata wipe via the BCB and breaks the `fastboot boot`
   dev loop. A physical attacker can re-unlock from the fastboot menu
   (pre-FRP device, on-device confirmation only).

   **Correction (2026-12-07, consultant review —
   [kern-nexus-bootloader-locking.md](kern-nexus-bootloader-locking.md)):**
   multiple owner reports show a locked hammerhead *does* refuse
   `fastboot boot`/`flash`/`erase` ("not supported in locked device",
   an LG-specific string our earlier strings pass missed), so locking
   does buy fastboot lockdown. It still does not verify images, and
   unlock-then-Vol-Down can skip the BCB wipe boot entirely, so
   confidentiality must come from encryption with an off-device key
   (SeedKeeper-sealed store), with locking/wipe as extra layers only.
   The project has nevertheless decided against locking for now
   (risk/inconvenience vs marginal gain without a sacrificial unit);
   the BCB wipe handler and card-sealed store are the layers being
   built instead.
2. **The kernel modem strip is real, shipped, and sufficient for the
   kern payload — keep it as the primary control.** Both shipped kernel
   configs have `CONFIG_MSM_PIL_MSS_QDSP6V5` off (VERIFIED); with the
   `pil-q6v5-mss` driver absent, no `/dev/subsys_modem` exists, nothing
   calls `pil_boot("modem")`, and the Hexagon MSS is never taken out of
   reset by kern/TWRP/bare userspace (VERIFIED in code, §B1).
3. **The residual modem hole is not in kern — it is the untouched `boot`
   partition.** A plain power-on boots the stock Android kernel in
   `boot`, which *does* contain `pil-q6v5-mss` and will load the signed
   modem firmware from the radio partition (~46 MB MPSS + MBA,
   VERIFIED, §B0). The only kernel-independent way to close that hole is
   to empty the `modem` (radio) partition — feasible and low brick risk
   (LK never reads that partition; recovery is `fastboot flash radio`),
   but it must be sacrificial-tested for Android boot-time/init effects
   before fleet use (§B2).
4. **Runtime gating (DT removal, regulator writes, not mounting
   `/firmware`) adds nothing over (1)+(2)** for the kern kernel and does
   not protect any other kernel. Not mounting `/firmware` is already the
   case in both kern variants and is free; keep it that way.
5. **Tamper-evidence must be anchored outside the recovery partition.**
   dm-verity/AVB-style checks inside the image that checks itself are
   circular without an LK root of trust. Viable anchors on this hardware:
   operator-compared boot hash (displayed by kern), and/or expected-hash
   on the SeedKeeper card (§A4).

Recommendations, in short: **keep unlocked; keep the kernel strip and its
build gate (extend the gate explicitly to the bare build); test an
emptied valid-FAT radio image on a sacrificial unit and adopt it for
fleet devices if stock Android still boots acceptably without telephony;
run one sacrificial lock/unlock experiment to convert §A inferences into
facts before ever revisiting locking.**

---

## A) Locking the bootloader with kern-nexus in `recovery` (and/or `boot`)

### A0. Boot chain on hammerhead (VERIFIED + general Qualcomm docs)

```
PBL (mask ROM, QFPROM secboot fuses)
 └─ SBL1 ─┬─ RPM, TZ, SDI        (partition "bootloader" HHZ20h =
          └─ aboot (LK)           sbl1/tz/rpm/aboot/sdi/imgdata entries,
             ├─ boot.img          verified in BOOTLDR header of the
             └─ recovery.img      inspected bootloader image)
                 └─ kernel + ramdisk (+ appended DTB)
```

* VERIFIED: `bootloader-hammerhead-hhz20h.img` is a `BOOTLDR!` container
  with named payloads `sbl1`, `tz`, `rpm`, `aboot`, `sdi`, `imgdata`
  (offsets/sizes at entry+0x10; `tz` ELF at 0x4c034). No modem payload —
  MPSS is **not** loaded by SBL1/LK (see §B0).
* VERIFIED (strings in HHZ20h aboot): `SECURE BOOT`, `LOCK STATE`,
  `SIGNING`, `secured device: %d`, `secboot_authenticate failed`,
  `Device unlocked: %s`, `Device tampered: %s`, `devinfo`, and the
  signed-kernel path strings `use_signed_kernel=%d, is_unlocked=%d,
  is_tampered=%d.`, `Authenticating boot image (%d): start`,
  `ERROR: Invalid secure image`.
* General Qualcomm secure-boot model (Qualcomm docs, *Secure boot* /
  *Enable secure boot*): PBL authenticates the next stage against the
  hash of the root certificate blown into QFPROM eFuses; SBL1 in turn
  authenticates TZ/RPM/aboot. "SECURE BOOT - enabled" +
  "SIGNING - production" on the fastboot screen therefore describes
  this **Qualcomm/OEM chain up to aboot**, which is exactly the part we
  do not modify. It says nothing by itself about whether aboot then
  verifies the Android boot/recovery images (§A2).

### A1. What `oem lock` does on hammerhead; does `flashing lock` exist?

**VERIFIED in HHZ20h binary:**

* Commands exist as strings: `oem unlock`, `oem lock`,
  `oem device-info`, plus LG additions (`oem dload`, `oem format`,
  `oem set-rev/unset-rev`, `oem off-mode-charge`, `reset-device-info`).
  On-device menu strings: `unlock_yes` = *"Yes - Unlock bootloader
  (may void warranty)"*, `unlock_no` = *"Do not unlock bootloader and
  restart phone"* — unlock requires physical button confirmation.
* Lock state is stored in the plain **`devinfo` partition**
  (`device_info` struct with `is_unlocked`/`is_tampered`; string
  `devinfo` present; upstream `write_device_info_mmc()` writes it at
  the start of the `devinfo` partition, or at the end of `aboot` where
  no devinfo partition exists). It is **not** in RPMB on this device
  (no devinfo-RPMB path in HHZ20h; RPMB appears only as a TZ rollback
  label string). Later devices moved devinfo to RPMB
  (`USE_RPMB_FOR_DEVINFO`) — hammerhead predates that.
* Wipe machinery is present: `--wipe_data`,
  `emmc_set_recovery_cmd_wipe_data`, `recovery_wipe_data`,
  *"if flashing complete, then goto the recovery wipe data."*

**INFERENCE (strong, from upstream LK lineage):** in Qualcomm LK,
`cmd_oem_lock()` → `set_device_unlock(UNLOCK, FALSE)` →
`set_device_unlock_value()` (sets `device.is_unlocked = 0`, writes
devinfo) → writes BCB `recovery\n--wipe_data` to `misc` → reboots into
recovery. The *same* wipe path runs for lock and unlock (lk2nd
`app/aboot/aboot.c:2991-3045`, `cmd_oem_lock` at :4935). So on
hammerhead expect: **locking schedules a userdata wipe, executed by
whatever recovery interprets the BCB.** Two kern-specific wrinkles:

* *Bare variant:* `components/nexus5/platform/bare_init.c` never reads
  `misc`/BCB (VERIFIED by grep; it mounts only `mmcblk0p27` cache or
  `mmcblk0p28` userdata as `/data`, and never formats on mount
  failure). The BCB would sit unconsumed until some other recovery
  (e.g. stock Android recovery, if ever booted) acts on it.
* *TWRP variant:* whether TWRP's recovery main honours `--wipe_data`
  from BCB on this build is **not verified** — test required. If it
  does, `/data/kern` (PIN/settings/state) is wiped on the lock/unlock
  transition.

**`flashing lock`:** no `flashing lock`/`flashing unlock` strings in
HHZ20h (VERIFIED by absence in strings output), and AOSP's *Running
code* docs state pre-2015 Nexus devices use `fastboot oem lock`, 2015+
use `fastboot flashing lock`
(https://source.android.com/docs/setup/test/running). INFERENCE:
`fastboot flashing lock` on hammerhead fails with "unknown command";
use `fastboot oem lock`. (lk2nd maps both names to the same handler,
but that is a later convenience in that fork, not evidence for HHZ20h.)

**Refusal/idempotence states (INFERENCE from upstream):** locking an
already-locked device is a no-op `OKAY` ("Device already : locked!");
unlocking requires the on-device menu; on newer devices unlock is
additionally gated by `is_allow_unlock`/FRP state, which does not exist
on hammerhead (no FRP partition in fstab — VERIFIED).

### A2. With secure boot enabled + locked, does LK verify boot/recovery?

This is the crux, and the evidence says **no — not on hammerhead**:

1. VERIFIED: factory `boot.img` and `recovery.img` from
   `image-hammerhead-m4b30z.zip` have **no appended signature page**.
   For both, `len == page_size(2048) + round_up(kernel) +
   round_up(ramdisk)` exactly (tail = 0; `second_size = dt_size = 0`).
   In upstream LK, when signed-kernel verification is on and the device
   is locked, LK reads a signature page at `imagesize_actual` and calls
   `verify_signed_bootimg()` (lk2nd `aboot.c:2406-2416` region,
   `boot_linux_from_mmc`). A shipped-locked device booting unsigned
   factory images is incompatible with that path being enabled.
2. VERIFIED: hammerhead has no `vbmeta` or `keystore` partition
   (TWRP `etc/recovery.fstab` / `fstab.hammerhead` list only system,
   userdata, cache, persist, modem/firmware, boot, recovery, misc,
   radio, sbl1, tz, rpm, sdi, aboot, imgdata, modemst1/2). Android
   Verified Boot (the `VERIFIED_BOOT`/`VERIFIED_BOOT_2` LK features)
   cannot operate without those partitions.
3. VERIFIED: lk2nd `project/msm8974.mk` defines neither
   `_SIGNED_KERNEL` nor `VERIFIED_BOOT`; `target_use_signed_kernel()`
   (`include/target.h:154`) returns 1 only `#if _SIGNED_KERNEL`.
   The flash/erase/boot fastboot restrictions in that codebase are
   likewise `#if VERIFIED_BOOT`-gated (`"Partition flashing is not
   allowed"`, `"unlock device to use this command"`, `"device is
   locked. Cannot erase"` — **none of these strings exist in HHZ20h**,
   VERIFIED by absence).
4. The verification *code* is compiled into HHZ20h (strings in §A0) —
   dead code when `_SIGNED_KERNEL` is 0, which is consistent with
   (1)–(3): Qualcomm's generic msm8974 LK is shared across targets,
   some of which (e.g. Sony) enable signed kernels, hammerhead evidently
   does not.

**Which key is fused, and can a custom-signed image ever boot locked?**

* The QFPROM-fused hash anchors the chain **PBL → SBL1 → TZ/RPM →
  aboot** (Qualcomm secure-boot docs). The private keys are
  Qualcomm/LG production signing keys (CASS chain); they are not
  available to us, and the fused hash cannot be changed. A
  custom-built *aboot/bootloader* can therefore never boot — but we
  never modify that partition; kern lives in `recovery`.
* For boot/recovery images there is, on the evidence above, **no LK
  signature check to pass at all** on hammerhead, locked or unlocked.
  A custom-signed image is neither needed nor (in the `_SIGNED_KERNEL`
  sense) even definable: there is no enrollment command, no custom-key
  storage, no `avb_custom_key` in HHZ20h (VERIFIED by absence; contrast
  lk2nd `VERIFIED_BOOT_2` code). INFERENCE: the `is_tampered` devinfo
  flag, which upstream sets only on signed-kernel verification failure,
  is consequently never set by booting kern — `oem device-info` would
  report tampered=false even with our recovery installed. (Worth
  confirming in the sacrificial test, §A3.)

Caveat: this is an inference chain from binary+artifact evidence, not a
disassembly proof of HHZ20h's `target_use_signed_kernel()` return value
and not a device test. It is, however, mutually consistent across four
independent artifacts, and the failure mode if wrong is detectable on a
sacrificial unit before any fleet decision (§A3).

### A3. Locking today with an unsigned custom recovery installed

Predicted behaviour branches:

**(i) If §A2 inference is correct (expected):** kern recovery still
boots locked — LK loads `recovery` without verification. What locking
may or may not block is host-side fastboot operations
(`flash`/`boot`/`erase`); in upstream those checks are VERIFIED_BOOT-
gated and those strings are absent in HHZ20h, so possibly **nothing at
all changes except the devinfo flag and the BCB wipe_data reboot**.
Even in the worst sub-case (flash/boot refused while locked), recovery
is: enter fastboot (Vol-Down+Power — LK is in the untouched `aboot`
partition, always reachable), `fastboot oem unlock`, confirm on-device,
done. No Android boot is needed (pre-FRP), so the "locked + no OS +
cannot unlock" trap that affects Nexus 5X/6-era devices does not apply.
**Not a hard brick.** Soft-brick risks are operational: BCB wipe_data
consumed by a recovery that honours it (userdata/`/data/kern` loss),
or a wipe-data loop if the recovery in place mishandles BCB.

**(ii) If LG did enable signed-kernel verification in HHZ20h**
(contrary to §A2 evidence): locked + unsigned recovery →
`verify_signed_bootimg()` fails → `is_tampered=1` persisted to devinfo.
Upstream old-LK behaviour then just continues booting (tamper flag +
optional `ASSERT_ON_TAMPER`); VERIFIED_BOOT-era LK instead reboots to
recovery / asserts — the "bootloop after relock with custom recovery"
folklore (XDA Nexus 6/6P threads, generic Nexus guides warning "do not
relock unless fully stock… may brick", e.g.
https://xdaforums.com/t/guide-unlock-root-flash-for-nexus-5x.3206930)
mostly comes from those VB devices and is frequently repeated for
hammerhead without evidence. Recovery would still be the same
fastboot-menu unlock; LK itself is never at risk because we never
touch `bootloader`/`aboot` partitions.

**Required experiment (sacrificial unit, factory image at hand):**
stock-boot a factory unit once (record `oem device-info`), flash kern
release to recovery, `oem lock`, then record: (a) does kern still boot
from the bootloader menu? (b) do `fastboot flash`/`boot`/`erase` fail?
(c) `oem device-info` tampered/unlocked values; (d) is `/data` wiped on
the lock/unlock transitions in both TWRP and bare variants? (e) does
`flashing lock` fail as predicted? Until then, treat locking as
**unverified and potentially destructive to `/data/kern` state**.

### A4. Is there a viable locked, tamper-evident setup?

* **Owner-key verified boot: no.** No enrollment mechanism exists in
  stock hammerhead LK (§A2). Chaining a verifiable second stage would
  require lk2nd (or similar) as the *recovery/boot* payload — lk2nd is
  itself loaded unauthenticated by stock LK from the boot/recovery
  partition, so an attacker replaces lk2nd and our checker together.
  It adds a layer of complexity and brick surface for no anchor.
* **Payload self-verification (dm-verity-like): circular alone.**
  `CONFIG_DM_VERITY=y` / `CONFIG_DM_ANDROID_VERITY=y` are in the shipped
  config (VERIFIED), but dm-verity's root hash must arrive from a
  trusted source; here it would be stored in the same recovery image
  being checked. Same circularity for any "kern hashes itself at boot"
  scheme *unless* the expected value lives outside attacker-writable
  storage. devinfo is plain eMMC (writable by unlocked LK / root
  recovery) — not an anchor. RPMB exists on the eMMC in principle, but
  provisioning/use on hammerhead requires TZ-held keys we do not control
  (HHZ20h has no devinfo-RPMB path) — not a practical route.
* **What does work (ranked):**
  1. **Operator-compared boot hash.** kern (bare PID1 or TWRP stub)
     displays SHA-256 over kernel+ramdisk+kern/camd binaries at
     startup; the operator compares against a printed/known-good value
     (the trust ritual already used for signers). Tamper-*evident* to a
     checking human; zero code-anchor needed.
  2. **Card-anchored hash.** Store the expected recovery-image hash on
     the SeedKeeper NFC card (existing applet/PIN infrastructure):
     kern refuses to proceed (or loudly warns) if the measured image
     hash differs. Possession+PIN on the card is the anchor; an
     offline attacker replacing recovery but not holding the card
     cannot forge the expected value. This is the strongest
     self-contained option available on this hardware and reuses
     shipped components.
  3. **Lock as a speed-bump only** (if the §A3 test shows flash/boot
     are actually refused while locked): raises the bar for a casual
     host-side fastboot attacker, does nothing against a physical
     attacker who can menu-unlock. Weigh against the BCB-wipe and
     lost-dev-loop costs (§A5).

### A5. Threat-model implications & recommendation

What locking buys for an air-gapped signer whose recovery is custom and
unsigned:

* **Vs. physical attacker:** ~nothing. Pre-FRP hammerhead unlock is a
  fastboot-menu button press. If the BCB wipe is honoured by the
  installed recovery, unlock destroys userdata (availability loss, and
  arguably a feature — attacker gets a wiped device); if ignored (bare
  kern), the attacker gets a fully working signer slot with our kern
  replaced by theirs. Seeds are not persisted on device by design and
  SeedKeeper secrets live on cards, so confidentiality does not depend
  on lock state either way.
* **Vs. casual/host fastboot misuse:** possibly something (unverified,
  §A3) — an attacker who only gets a USB host session, not physical
  menu access, might be blocked from flashing. This is the only
  scenario where locking helps, and it is also the scenario the
  sacrificial test can confirm cheaply.
* **Costs:** BCB-wipe risk to `/data/kern` on every lock/unlock
  transition; loss of the `fastboot boot` dev/test loop (every update
  becomes unlock→(wipe)→flash→relock); a false sense of "verified
  boot" that the hardware does not actually provide; and it does
  **nothing** about the untouched stock `boot` partition (§B) — a
  locked device still happily boots signed stock Android from `boot`.

**Recommendation A:** Ship unlocked. Spend the effort on (A4.1) boot-hash
display now and evaluate (A4.2) card-anchored verification as a feature.
Run the §A3 sacrificial experiment for knowledge; revisit locking only
if it demonstrably blocks fastboot operations *and* the BCB behaviour
in both kern variants is understood and acceptable. Never lock a unit
whose only copy of needed state is in `/data/kern`.

---

## B) Neutering the modem firmware

### B0. What the modem actually is on hammerhead (VERIFIED from artifacts)

**Radio (modem) partition** — `radio-hammerhead-m8974a-2.0.50.2.30.img`,
46,581,248 B, FAT16 (volume label `2.0.50.2.30`), flashed with
`fastboot flash radio …` (`flash-base.sh`). Single directory `/image`
with 24 files, 46,325,925 B total:

| file | size | identity (parsed) |
|---|---|---|
| `mba.mdt` | 84 B | ELF32, `ET_EXEC`, machine 164 (Hexagon/QDSP6), entry `0x0d800000`, 1 PT_LOAD |
| `mba.b00` | 236,400 B | MBA segment loaded at `0x0d800000` |
| `modem.mdt` | 8,156 B | ELF32 DSP6, entry `0x08000000`, 26 phdrs; phdr 0 is the **hash segment** (flags `0x07000000`, memsz 0 — certs/hash table lives here); load segments at `0x08000000`…`0x0cf11000`, largest `modem.b14` 30,721,712 B at `0x08222000` |
| `modem.b00`…`b24` | 884 B…30 MB | MPSS segments; gaps at b04/b05/b07/b10/b20/b21 are zero-size phdrs in the .mdt |

`android-info.txt` pairs this radio with bootloader HHZ20h
(`require version-baseband=M8974A-2.0.50.2.30`,
`require version-bootloader=HHZ20h`) — i.e. the radio image is
version-checked by the *flasher scripts*, not by any boot stage.

**Vendor tar** (`hammerhead-m4b30z-vendor.tar.xz`) contains **no**
`modem.*`/`mba.*` — the modem lives only in the radio partition. It does
contain the *other* PIL images, which is a useful map of what must NOT
be broken:

* `adsp.mdt`/`adsp.b00…b12` — LPASS audio DSP (kept: `MSM_PIL_LPASS_QDSP6V5=y`)
* `venus.mdt`/`venus.b00…b04` — Venus video core (kept:
  `MSM_PIL_VENUS=y`)
* `cmnlib.mdt/b00…b03`, `keymaster.mdt/b00…b03` — TrustZone apps,
  loaded on demand via QSEECOM/SCM-PAS (`pil-tzapps.c`:
  `pas_init_image(PAS_TZAPPS, …)`), with `qseecomd`/`libQSEEComAPI.so`
  in userspace
* `MTP_*.acdb` — audio calibration databases (consumed by the LPASS
  side via Android audio services; not a modem component, loads nothing
  by itself)
* `gps.msm8974.so`, `sensors.qcom`, `bcm2079x-b5_*.ncd` (NFC),
  `bcm4335c0.hcd` (BT patchfile — Broadcom combo chip, separate from
  the Qualcomm modem; already excluded from kern ramdisk per
  `check-airgap.py`)

**How the Hexagon modem gets loaded (VERIFIED in kernel source):**

1. DT node `qcom,mss@fc880000`, `compatible = "qcom,pil-q6v5-mss"`
   (`linux/arch/arm/boot/dts/msm8974.dtsi:1238`): registers
   `qdsp6_base/halt_base/rmb_base/restart_reg`, `vdd_mss-supply =
   <&pm8841_s3>`, `vdd_cx/mx/pll`, `qcom,firmware-name = "mba"`,
   `qcom,pil-self-auth`, SMP2P GPIOs (err-fatal, err-ready =
   proxy-unvote, stop-ack in; force-stop out). No hammerhead-specific
   override in `msm8974-hammerhead*` DTSI files (VERIFIED by grep).
2. Driver `pil-q6v5-mss.c` (958 lines): probe registers subsys
   `"modem"` (`pil_subsys_init`), wdog/err-fatal/stop-ack IRQs, and an
   ADSP-state notifier. `mss_start()` (:625) =
   `pil_boot(q6_desc)` then `pil_boot(mba_desc "modem")`.
3. `pil_boot()` in `peripheral-loader.c` (:~560): `request_firmware(
   "<name>.mdt")`, ELF sanity, `pil_init_mmap()`, `ops->init_image`,
   per-segment `request_firmware_direct("<name>.b%02d")` to the phdr
   paddr, `ops->verify_blob()` per segment, `ops->proxy_vote()`,
   `ops->auth_and_reset()`.
4. For the modem desc, those ops are the MBA ops
   (`pil_mba_init_image/verify_blob/auth`, :359-454): the .mdt metadata
   (hash segment + phdrs) is DMA-copied, its phys address written to
   `RMB_PMI_META_DATA`, `CMD_META_DATA_READY` rung, and the driver polls
   `RMB_MBA_STATUS == STATUS_META_DATA_AUTH_SUCCESS (3)` with
   `modem_auth_timeout_ms = 10000`. Segments are then fed with a running
   length counter (`RMB_PMI_CODE_LENGTH`); final
   `STATUS_AUTH_COMPLETE (4)` gates out-of-reset.
5. `pil_mss_reset()` (:242): vote `vdd_mss` regulator + external BHS,
   deassert `restart_reg`, enable AHB/AXI/ROM clocks, write MBA entry
   to `RMB_MBA_IMAGE`, `pil_q6v5_reset()`, then `wait_for_mba_ready()`
   (PBL status then XPU-unlocked, `pbl_mba_boot_timeout_ms = 1000` per
   poll). The Hexagon PBL (ROM) authenticates MBA; MBA authenticates
   the MPSS image against the hash segment — **Qualcomm+OEM signed,
   anchored in the Hexagon PBL/fuses, not in TZ/SCM** on this
   self-auth path. (Contrast `pil-tzapps.c`/`scm-pas.c`
   `pas_init_image(PAS_*)`, used for TZ apps and for modem on other
   platforms; `scm-pas.h` enum includes `PAS_MODEM` for those.)
   Forged/emptied segment *content* is therefore rejected by MBA even
   if a kernel could be induced to load it — but see §B2: we do not
   need MBA to reject anything if the loader never runs.
6. Trigger: `subsystem_restart.c` creates misc device
   `/dev/subsys_modem` (`subsys_misc_device_add`, name `subsys_%s`);
   `open()` → `subsystem_get("modem")` → `subsys_start()` →
   `desc->start`, then `wait_for_err_ready()` (10 s completion timeout,
   :429). In stock Android the opener is RIL/vendor userspace
   (`qmuxd`, `netmgrd`, `libril-qc-qmi` in the vendor tar; live-device
   measurement recorded in `components/linux/profiles/hammerhead.list`
   header: `pil-q6v5-mss bound, /dev/subsys_modem, /smemcntl0..7,
   /firmware/image/modem.mdt + b00..b24, rmnet0..8`).
7. Firmware source: Android mounts the modem partition (vfat) at
   `/firmware` (VERIFIED: TWRP `fstab.hammerhead` line
   `…/by-name/modem /firmware vfat ro…` and `etc/recovery.fstab`
   `/firmware vfat …/by-name/modem`), symlinks
   `/system/etc/firmware/modem.* → /firmware/image/modem.*`
   (AOSP `init.qcom.modem_links.sh` pattern), and init's firmware
   servant answers the kernel `firmware_class` uevent by copying from
   that path. In kern images the servant/mount are absent (§B1) — but
   that is defence in depth, not the primary control.

What waits on the modem, and boot-time costs (VERIFIED in code):

* Initial start (`/dev/subsys_modem` open): if `pil_boot` fails,
  `subsys_start()` returns the error to the opener immediately — rild
  fails to open the modem, Android continues without telephony. If
  `pil_boot` *succeeds* but err-ready IRQ never fires, the open blocks
  up to 10 s (`wait_for_err_ready`).
* SSR restart path (`subsystem_powerup()`, :471): powerup failure or
  err-ready timeout **panics** (`LGE_HANDLE_PANIC` magic +
  `panic("Timed out waiting for error ready: %s!")`). This path needs
  a live driver + wdog/err-fatal IRQ to trigger a restart in the first
  place; with the driver compiled out there is no trigger. Modem
  restart orders (`_order_8x60_*` in `subsystem_restart.c`) are
  8x60/8960 orderings; MSM8974 subsystems are not coupled to modem
  restart by those tables.
* `pm2.c` idle handshake (`CONFIG_MSM_IDLE_WAIT_ON_MODEM=0` in shipped
  config) — zero wait configured.
* LPASS (`pil-q6v5-lpass.c:521`) registers a `"modem"` subsys notifier
  for the audio voice service sysfs node. `subsys_notif_register_
  notifier()` creates/finds a notif-info by name and does not require
  the modem subsys to exist; LPASS probe therefore does not fail when
  the modem driver is absent (consistent with shipped images booting —
  `docs/status.md` §1: camera+QR verified on bare, audio path kept).

Residual pre-kernel activation (VERIFIED architecture):

* SBL1/TZ/RPM/LK run before the kernel but **none of them loads MPSS**
  (no modem payload in HHZ20h; MPSS load is HLOS-PIL-only, §B0.5).
  RPM votes regulators/clocks on behalf of clients; with no PIL client
  voting, `vdd_mss` (pm8841_s3) gets no 1.05 V proxy/active vote from
  HLOS. The MSS Hexagon sits in its reset state (`restart_reg`
  asserted) until a kernel deasserts it — that deassert exists only in
  `pil_mss_reset()`.
* There is no independent "emergency call" hardware path on MSM8974:
  voice/data/emergency all require MPSS firmware execution. If MPSS
  never leaves reset, the RF PA is never biased.
* NFC is a separate Broadcom chip (I2C `bcm2079x@77`, IRQ 59, own
  firmware `.ncd` files; `CONFIG_NFC_BCM2079X=y` in shipped config,
  VERIFIED). It has no MSS regulator/DT dependency (node in
  `msm8974-hammerhead-nfc.dtsi` carries no vdd_mss supply) and is
  unaffected by every modem option below.
* GPS on MSM8974 lives in the modem subsystem (userspace
  `gps.msm8974.so` + GSS); `CONFIG_MSM_PIL_GSS` is off in shipped
  config. Neutering the modem also kills GNSS — kern has no GPS
  dependency (camera/NFC only), so this is a noted side effect, not a
  regression.

### B1. Option 1 — kernel excludes PIL_MSS (current shipped state)

**VERIFIED current state** (both `/tmp/kern-nexus/ko/.config` and
`ko-bare/.config`):

```
# CONFIG_MSM_PIL_MSS_QDSP6V5 is not set     <- Tier-1 strip, hammerhead.list
# CONFIG_MSM_PIL_MODEM is not set
# CONFIG_MSM_PIL_MODEM_QDSP6V4 is not set
# CONFIG_MSM_PIL_RIVA / _PRONTO / _TZAPPS / _GSS is not set
CONFIG_MSM_PIL=y                            <- kept: framework
CONFIG_MSM_PIL_LPASS_QDSP6V5=y              <- kept: adsp.mdt (audio)
CONFIG_MSM_PIL_VENUS=y                      <- kept: venus.mdt (GPU/video)
CONFIG_MSM_SMD=y, CONFIG_MSM_RPM_SMD=y, CONFIG_MSM_SUBSYSTEM_RESTART=y,
CONFIG_MSM_SCM=y, CONFIG_QSEECOM=y          <- shared transports, kept
CONFIG_NFC_BCM2079X=y
# CONFIG_MSM_RMNET* / CONFIG_MODEM_SUPPORT / CONFIG_MSM_RESET_MODEM off
CONFIG_DM_VERITY=y (inert, see §A4)
```

Enforcement: `components/linux/profiles/hammerhead.list` Tier-1 (with
the measured live-device account quoted in §B0.6), `apply-defconfig.py
--check` in `scripts/build-kernel.sh` (fails the build if a `select`
re-enables the symbol), `scripts/check-airgap.py` forbidden-symbol gate
(`^CONFIG_MSM_PIL_MSS_QDSP6V5$`), and `build-kernel.sh` step 7 printing
the symbol. The bare build goes through the same `build-kernel.sh`
profile path (VERIFIED config above) — but note `build-image-bare.sh`
itself only greps DEVTMPFS/wipe symbols; the PIL_MSS guarantee for bare
rests on `build-kernel.sh`, so the check-airgap gate should ideally be
wired into the bare image step too (§B4).

Feasibility: **proven** — shipped standard and bare images boot, camera
(cache-as-`/data` bare) and NFC work (`docs/status.md` §1,
`docs/design.md` §10). Boot cost of the strip: none; there is no modem
wait anywhere in the kern boot path (no driver → no subsys → no
err-ready wait; `MSM_IDLE_WAIT_ON_MODEM=0`).

Can anything re-enable the modem under this kernel?

* LK/SBL1: no (never load MPSS).
* TZ: QSEECOM is on, but needs userspace (`qseecomd` is stripped from
  the kern ramdisk — `KEEP_KEYSTORE=0` path in
  `build-stub-ramdisk.sh` removes keystore/qseecom pieces) and in any
  case TZ apps are not MPSS; TZ cannot drive the Hexagon out of reset
  without the HLOS PIL path (PAS_MODEM is not used by the 8974
  self-auth driver).
* ACDB files: inert data; the LPASS ADSP is a different Hexagon
  (adsp.mdt) that cannot load MPSS.
* Crash/self-reloc recovery: SSR restart requires the driver; absent.
* Runtime unbind/bind: there is no driver to bind; the DT node is
  simply never matched (`pil-q6v5-mss` platform driver not compiled —
  `build-kernel.sh` post-boot checklist item 2, items 3–5 expect
  exactly this state).

Residual risk of Option 1 alone: **any other kernel booted on the same
device re-enables the modem.** Concretely, plain power-on and
"reboot to Android" (bare Vol-gate timeout path in
`bare_init.c:bare_vol_gate()`; TWRP "Reboot → System") boot the
untouched stock `boot` partition, whose kernel has `pil-q6v5-mss` and
whose Android init opens `/dev/subsys_modem`. The strip protects the
kern *payload*, not the *device*. That is the gap Option 2 closes.

### B2. Option 2 — flash modified/emptied modem firmware to the `modem` partition

Mechanism: replace the FAT16 radio image with a **valid empty FAT16**
(same partition size, `/image/` empty or absent), flashed via
`fastboot flash radio empty-fat.img` while unlocked (or, on device,
via TWRP's Firmware partition handling).

Why this works against *every* kernel: with `mba.mdt`/`modem.mdt`
absent, any PIL-capable kernel fails at the first
`request_firmware("mba.mdt")` in `pil_boot()` — *before* any Hexagon
reset, regulator vote beyond proxy, or MBA authentication
(`peripheral-loader.c` pil_boot order, §B0.3). Removing only
`modem.*` but keeping `mba.*` is worse: the Hexagon is reset and runs
PBL→MBA, then fails header authentication after up to
`modem_auth_timeout_ms` (10 s) polls — brief MSS power-on during a
failed attempt, and slower failure. **Empty the whole `/image`
directory (both mba and modem) for fail-fast, always-rejected
behaviour.** Forged content is not a concern: even a crafted FAT with
fake files is rejected by MBA's signature check (§B0.5); empty is the
clean, deterministic failure mode.

Brick/recovery risk: **low, with one interaction to respect.**

* LK/SBL1 never read the `modem` partition (VERIFIED: no modem payload
  in HHZ20h; boot flow loads boot/recovery only). A corrupt/empty radio
  cannot brick the bootloader or fastboot.
* The partition is **not signature-checked by the flasher**: LK writes
  whatever image `fastboot flash radio` sends (stock `flash-base.sh`
  does exactly this with the factory FAT). There is no
  partition-level signed-modem gate to trip.
* Recovery from a bad radio image = reflash the factory
  `radio-hammerhead-m8974a-2.0.50.2.30.img` (keep a copy in the build
  inputs; it is already in `artifacts/`). This requires an *unlocked*
  LK — i.e. Option 2 must not be combined with bootloader locking
  until §A3 is tested. Another reason to keep units unlocked (§A5).
* **Never touch `modemst1`/`modemst2` (EFS) or `persist`:** NV/calibration
  identity lives there, not in `modem`. Factory reflash of radio does
  not restore EFS — but nothing in Option 2 erases it. Document this in
  any provisioning script in screaming capitals.
* Format choice: a **valid empty FAT16** sized to the partition, not
  zeros. Android/TWRP mount `/firmware` with `wait` in fstab; a valid
  (empty) FAT mounts instantly and init proceeds; a zeroed partition
  fails the mount and adds init errors/delays (INFERENCE from fstab
  semantics — sacrificial test should confirm boot-time delta).
* Expected stock-Android behaviour with empty radio (INFERENCE,
  test required): Android boots, telephony dead — RIL cannot open
  `/dev/subsys_modem` because `subsystem_get` fails in `pil_boot`
  before err-ready wait; vendor daemons (`qmuxd`/`netmgrd`) log errors
  and retry/exit depending on init restart policy. Boot-time cost is
  bounded by those service restarts, not by a kernel panic (the panic
  path is SSR-only, §B0). Verify on the sacrificial unit: cold boot to
  launcher, time it, confirm no bootloop, confirm kern recovery still
  boots and TWRP boots (TWRP mounts `/firmware` only on demand for
  backup/restore — empty FAT is fine there too).
* Interaction with kern: none. Kern never mounts `modem` (bare:
  VERIFIED no mount; TWRP stub: never mounts Android — mounts happen
  only if the operator uses TWRP's partition backup UI).
* Operational cost: the device can never be a telephone again until
  the factory radio is reflashed. For a signer fleet that is the
  point; label it in provisioning docs so nobody "fixes" it back.

### B3. Option 3 — runtime actions (DT removal, regulator/clock gating, unload, not mounting `/firmware`)

| action | effect under kern kernel | protects other kernels? | verdict |
|---|---|---|---|
| Remove/disable `qcom,pil-q6v5-mss` DT node (`msm8974.dtsi:1238`) | identical to Kconfig-off (driver never probes) | No — DT is inside our zImage-dtb; stock boot has its own DT | Redundant with B1; extra churn in a shared DTSI risks LPASS/Venus neighbours for zero gain |
| Regulator/clock gating (`vdd_mss` pm8841_s3, cxrail BHS, `restart_reg`) | MSS rail already gets no vote without PIL proxy votes; forcing the rail off at runtime fights RPM voting and could affect shared rails if mis-targeted (pm8841_s3 is the MSS rail, VERIFIED in DTSI, but RPM aggregates other clients) | No | Not recommended. One cheap exception: bare PID1 could assert `restart_reg` once at startup as belt-and-braces against any pre-kernel deassert — but no evidence LK/SBL1 deasserts it, and the register is only touched by the (absent) driver today. Skip unless §B0 evidence changes |
| `pil` unload / unbind at runtime | driver is built-in (`=y` in stock, absent in ours); nothing to unload | No | N/A |
| Do not mount `/firmware`; no firmware servant | already true: bare init mounts only cache/userdata; TWRP stub never mounts Android partitions; kernel firmware uevent has no consumer in bare (CPP is read from ramdisk `/lib/firmware` by camd patch, VERIFIED in `docs/kernel.md`) | No (stock Android mounts it itself) | Keep as free defence-in-depth. Alone insufficient: a kernel+servant combo could copy blobs into the rootfs and load them anyway — the driver absence (B1) is the enforcement point |

### B4. Recommendation B

1. **Keep Option 1 (kernel strip) as the primary control**, including
   `check-airgap.py` enforcement; wire that gate explicitly into the
   bare image build as well (today bare relies on `build-kernel.sh`'s
   profile verification + the printed step-7 check).
2. **Adopt Option 2 (emptied valid-FAT radio) for fleet/provisioned
   devices after a sacrificial test** (§B2 checklist). It is the only
   option that also covers the `boot`-partition Android resurrection
   path, and its brick risk is low and recoverable while unlocked.
   Provisioning must: record the factory radio image hash, flash the
   empty FAT to `radio` only, never touch `modemst1/2`/`persist`
   /`sdcard`, and verify kern still boots (both variants) afterwards.
3. **Skip Option 3** beyond retaining the current not-mounted posture.

---

## Open questions

1. **Sacrificial lock experiment (§A3):** exact HHZ20h behaviour on
   `oem lock` — BCB wipe? menu? flash/boot refusal while locked?
   `oem device-info` tamper values before/after kern recovery?
   `flashing lock` unknown-command confirmation? Does TWRP honour BCB
   `--wipe_data`; does bare kern leave BCB unconsumed forever?
2. **Empty-radio Android boot (§B2):** cold-boot time and service
   behaviour of stock Android with a valid empty FAT radio; any
   `firmware_mounts_complete` stall; TWRP Firmware backup/restore
   behaviour against empty FAT.
3. **Boot-partition policy:** the project rule is "never flash `boot`"
   (return-to-Android path). With an emptied radio, booting `boot`
   yields a modem-less Android — acceptable hardening, or should
   provisioning go further (e.g. erase `boot`)? That is a product
   decision outside this report; note erasing `boot` is not flashing
   it, but it removes the documented recovery-to-Android path.
4. **Card-anchored boot-hash verification (§A4.2):** SeedKeeper applet
   protocol extension to store a 32-byte expected image hash, and the
   kern-side measurement point (kernel+ramdisk read from `mmcblk0p20`
   before exec — care with the TWRP stub exec path and bare PID1
   self-measurement limits).
5. **LK `is_tampered` semantics on hammerhead:** confirm it stays
   `false` with kern recovery (predicted §A2) — if it flips, §A2's
   inference is wrong and must be revisited before any lock decision.
6. **RPMB provisioning on hammerhead eMMC:** is a usable RPMB key
   provisioned, and could TZ expose it to a payload-signed counter?
   (Assessed impractical in §A4; listed for completeness.)
7. **GPS collateral:** confirm no kern feature (now or planned) needs
   GNSS before adopting Option 2 fleet-wide (moot for current payload,
   §B0).

## Sources inspected

**On-disk (primary):** factory zip + radio FAT listing/`mba.mdt`/
`modem.mdt` ELF parse; HHZ20h `BOOTLDR!` table + strings; vendor tar
listing; `linux/` — `arch/arm/mach-msm/pil-q6v5-mss.c`,
`pil-q6v5.c`, `pil-q6v5-lpass.c`, `pil-tzapps.c`, `peripheral-loader.c`,
`subsystem_restart.c`, `subsystem_notif.c`, `scm-pas.{h,c}`,
`arch/arm/boot/dts/msm8974.dtsi`, `msm8974-hammerhead-nfc.dtsi`,
`drivers/base/firmware_class.c`, `drivers/misc/qseecom.c`;
`/tmp/kern-nexus/ko/.config` + `ko-bare/.config`;
`components/linux/profiles/hammerhead.list`,
`scripts/check-airgap.py`, `scripts/build-kernel.sh`,
`scripts/build-image-bare.sh`, `components/init-stub/`,
`components/nexus5/platform/bare_init.c`; TWRP ramdisk `fstab*` from
`artifacts/twrp-3.7.0_9-HH.R.17-MADV_WIPEONFORK.img`;
lk2nd clone (`app/aboot/aboot.c`, `include/target.h`,
`project/msm8974.mk`, `target/msm8974/rules.mk` MEMBASE 0x0F900000).

**Web:** AOSP *Running code* / bootloader locking docs
(https://source.android.com/docs/setup/test/running,
https://source.android.com/docs/core/bootloader/locking_unlocking);
Qualcomm *Secure boot* / *Enable secure boot* docs
(https://docs.qualcomm.com/bundle/publicresource/topics/80-70015-11/enable-secure-boot.html);
LK `app/aboot/aboot.c` upstream (android.googlesource.com/kernel/lk,
github.com/msm8916-mainline/lk2nd); DEF CON 27 *Exploiting Qualcomm
WLAN and Modem Over The Air* (MBA/pil_boot flow);
https://newandroidbook.com/Articles/aboot.html (aboot unlock semantics);
XDA Nexus lock/relock guides (treated as folklore-grade evidence,
flagged as such in §A3); Aleph Security Qualcomm EDL research
(devinfo/RPMB context, later devices).

---

## Appendix: on-device verification (2026-12-07)

Bare-dev boot (autostart, shell build) after a clean Android shutdown,
probed from the kern serial shell (busybox):

* `/sys/bus/platform/drivers` contains `pil-q6v5-lpass` and
  `pil_venus` only — **no `pil-q6v5-mss` driver** (compiled out via
  `CONFIG_MSM_PIL_MSS_QDSP6V5` off in both shipped configs).
* `dmesg | grep -i pil|modem|mss|subsys` shows only the lpass/venus
  "using secure boot" probe lines — no firmware request, no subsystem
  bring-up for the modem.
* `fc880000.qcom,mss` exists as a platform *device* (DT) with no bound
  driver; `qcom,msm-dai-q6-*` entries are the LPASS audio DSP's DAI
  endpoints, a different core that kern never starts (no audio use).
* Regulator summary has no modem rails active. (Clock debugfs is not
  present in this kernel config — `/sys/kernel/debug/clock` missing —
  so enabled-clock listing was unavailable; the driver-absence +
  dmesg + regulator evidence above is the basis for "MPSS stays in
  reset, clocks gated, no DDR mastering".)

Conclusion unchanged: in kern contexts the modem Hexagon is never
released from reset (only `pil_boot()` does that, and its driver is
not compiled in), so there is no second CPU with DDR access to leak
to. The remaining modem exposure is the untouched stock `boot`
partition booting Android — addressed by Option 2 treatment in §B.

**Clock-level confirmation (2026-12-07).**  The bare image now mounts
debugfs at PID1 setup, and the modem clocks were probed live in the
bare serial shell (autostart dev build, after a clean Android
shutdown): `gcc_mss_cfg_ahb_clk`, `gcc_mss_q6_bimc_axi_clk` and
`q6ss_xo_clk` all read `rate=0 enable=0`, and the RPM voter
`cxo_pil_mss_clk` reads `enable=0`.  Positive control in the same
boot: `camss_csi0_clk rate=200000000 enable=1` (camera streaming), so
the debugfs reads are live.  The modem Hexagon therefore has no clock
in kern contexts — it cannot execute or master DDR.  (Clock debugfs
lives at `/sys/kernel/debug/clk/`, per-clock `rate`/`enable` files;
there is no global enabled-clocks list in this kernel.)

**Cold-boot confirmation (2026-12-07, later).**  Repeated from a true
power-on: device fully off (USB cable disconnected — with the cable
attached, LK boots Android's charge daemon instead, which itself
starts the Android kernel), then powered on into recovery (bare dev
image, autostart).  Same result: `gcc_mss_cfg_ahb_clk`,
`gcc_mss_q6_bimc_axi_clk` and `q6ss_xo_clk` read `rate=0 enable=0`,
`cxo_pil_mss_clk` reads `enable=0` (its `rate=1000` is an RPM
voter readback quirk).  So the modem Hexagon is clock-gated from
power-on with no Android kernel involvement at any point.  The only
untested corner is panic/watchdog carryover (APSS warm reboot with
the modem previously up): kern holds no secrets that early, and the
modem cannot be (re)started by kern in any case (no driver), so the
residual exposure is at most a previously-started MPSS running until
RPM/LK reset it — with no kern data yet in RAM to leak.
