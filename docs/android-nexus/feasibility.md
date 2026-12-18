# Nexus 5 (hammerhead) on mainline Linux + latest Android — feasibility

*Status: assessment only, no code yet. Written 2026-12-14 from local
sources and upstream trees. Every claim below is either verified in a
tree/file named inline or flagged as unverified.*

## 1. Question and short answer

**Question.** The phone currently runs Android 16 (LineageOS 23.2,
Go, 2 GB) on the original Linux 3.4.113 vendor kernel. The Galaxy
Tab A 10.1 Wi-Fi port ([gtaxlwifi-lineageos](https://github.com/alessandro-fontana/gtaxlwifi-lineageos))
shows LineageOS 24.0 (Android 17) running on **mainline Linux 7.3**
on comparable-era hardware. Can hammerhead be ported the same way?

**Short answer.** Yes — with a scoped definition of "ported":

| Target | Confidence | Why |
|---|---|---|
| Mainline kernel boots hammerhead to a shell/display (postmarketOS-class) | **Proven** | Upstream DTS exists; postmarketOS, En Ser Labs (6.16) and masneyb's decade of patches all boot this exact board |
| LineageOS 24.0 / Android 17 **Go**, Wi-Fi model: display, touch, freedreno GPU, Wi-Fi, BT, sensors, charging, USB — silent (no built-in audio), emulated camera, no telephony | **High** | LineageOS `device/mainline/common` + `qcom-common` exist for exactly this; the armv7-only SM-T560 already runs LineageOS 24 on mainline 7.3 (see §3); hammerhead's SoC support upstream is far better than that tablet's |
| + SELinux enforcing, Lineage recovery on mainline, working suspend/cpufreq, FBE | Medium | All identified work items, none known-blocked; more calendar time than code |
| + NFC | Medium | Driver must be ported (no upstream BCM2079x); userspace HAL can be reused |
| + Camera (rear IMX179) | Low–medium, months | No MSM8974 CAMSS upstream (RFC patchset + new IOMMU series exist), no upstream IMX179 driver |
| + Built-in audio (WCD9320/Taiko) | Low, research-grade | No upstream codec driver; same-SoC Lumia 1520 effort reached SLIMbus enumeration in 2026 |
| + Cellular telephony/GPS (MPSS modem) | Low, possibly never (voice) | MPSS remoteproc crash-loops upstream; no mainline Android RIL for this modem; 2G/3G sunset removes much of the value |

So: **do the port as a Wi-Fi-first Go build** (the reference device
SM-T580 is itself the Wi-Fi-only variant — no modem at all), and
treat audio/camera/modem as later, separately-scoped phases.

**Scope decisions recorded 2026-12-14:** target LineageOS 24 /
Android 17; wanted v1 hardware includes Camera/NFC/GPS in addition
to display/touch/GPU/Wi-Fi/BT/sensors/charging/USB (see §3.3 for
what the local `kern-nexus` precedent does and does not transfer —
NFC is portable, camera needs a CAMSS port, GPS has no local
precedent and sits behind the modem); and **building Android is a
later phase — the current phase is kernel feasibility only**
(Phase 0 expanded in §10 accordingly).

One unverified data point: a Reddit post (r/androidafterlife,
"Android 17 on a 13-year-old Nexus 5, running a mainline Linux
kernel!") claims LineageOS 24 (Android 17 Go) on mainline 7.3.6 for
hammerhead with Wi-Fi/BT working. No public repository was found
for it (searched Dec 2026). Treat as encouraging, not reusable —
and worth contacting the author before starting Phase 1.

## 2. The current build (baseline)

Artifact under test: `../krux-nexus/artifacts/lineage-23.2-20261128-UNOFFICIAL-hammerhead_gms_go_2gb-signed.zip`
(1.1 GiB). OTA metadata: `post-sdk-level=36` (Android 16 QPR2),
`post-build=google/hammerhead/...:6.0.1/M4B30Z/...` fingerprint spoof,
2026-11 security patch. `boot.img` is Android boot header **v0**,
page 2048, kernel 7,388,872 B (zImage-dtb, DTB appended/scanned by
aboot), ramdisk 1,334,188 B, cmdline
`console=ttyHSL0,115200,n8 androidboot.hardware=hammerhead … androidboot.bootdevice=msm_sdcc.1`.

Sources (acroreiser forks, branch `lineage-23.2`):

| Repo | Role |
|---|---|
| `android_kernel_lge_hammerhead` | Linux **3.4.113** (verified: local `krux-nexus/linux/Makefile`) |
| `android_device_lge_hammerhead` | Device tree, HALs, `BoardConfig.mk` |
| `android_vendor_lge` (`hammerhead/`) | Proprietary files |

**Is the vendor repo used? Yes.** `BoardConfig.mk` ends with
`-include vendor/lge/hammerhead/BoardConfigVendor.mk`, and the vendor
makefile installs ~250 blobs. The load-bearing ones in the 3.4 build:

- GPU: `libEGL_adreno.so`, `libGLESv{1,2}_adreno.so`, `eglsubAndroid.so`
  (KGSL kernel driver), firmware `a330_pfp.fw`/`a330_pm4.fw`
- Gralloc/composer: `gralloc.msm8974`, `hwcomposer.msm8974` (ION-based)
- Audio: `audio.primary.msm8974`, ACDB calibration (`libacdbloader`,
  `*.acdb`), WCD9320/Taiko machine driver in kernel
- Camera: `mm-qcamera-daemon`, `camera.hammerhead`, chromatix libs,
  `cpp_firmware_v1_2_0.fw` (this is what `krux-nexus/camd` talks to)
- Sensors/GPS: `sensors.qcom.so` + ADSP sensor hub (SSPI), `gps.msm8974`
  (MPSS/IZat)
- Modem: `libril-qc-qmi-1.so`, `qmuxd`, `netmgrd`, `rmt_storage` …
- NFC: `nfc_nci.bcm2079x.default.so`, firmware `bcm2079x-b5_*.ncd`
- Keymaster/Widevine firmware (TrustZone images)

For a mainline port, **only firmware files transfer**
(`a330_pfp/pm4.fw` for freedreno, `adsp/sensors`/`modem` images if
those remoteprocs are ever enabled, `bcm2079x` NCD files, Venus —
unused). Every userspace blob above is bound to the 3.4 kernel ABI
(KGSL, ION-era gralloc, QMI-over-SMD, VFE/CPP camera ioctls) and
cannot be reused. That is the point of the port: those HALs are
replaced by mainline-common ones (Mesa/minigbm, ALSA, libcamera…).

Current layout (from `BoardConfig.mk`, all MiB):

| Partition | Size | Note |
|---|---|---|
| boot | 22.0 (23,068,672) | **tight** — see §6 |
| recovery | 22.0 | holds TWRP/Krux/kern images |
| system | 2514.6 (2,636,000,256) | plain ext4, no `super`, non-A/B |
| cache | 259.0 (271,744,512) | candidate extra `super` block device |
| userdata | 13087 (13,725,837,312) | room to carve a larger `super` later |
| metadata | — | `BOARD_USES_METADATA_PARTITION := true` already |

The build is Android **Go** (`common_mini_go_phone.mk`,
`go_defaults_512.mk` heritage, `SystemUIGo`), `TARGET_ARCH=arm`,
`armv7-a-neon`, `krait` CPU variant, no Vulkan, SELinux enforced
with `SELINUX_IGNORE_NEVERALLOWS` on user builds. Good news buried
in there: **Android 16 still builds and ships for 32-bit-only
`TARGET_ARCH=arm`** — the acroreiser tree is the proof. Android 17 /
LineageOS 24 arm support is proven by the SM-T560 port (§3).

Hardware (from the 3.4 DTS in `krux-nexus/linux/arch/arm/boot/dts/msm8974-hammerhead*`):

- SoC MSM8974 (Snapdragon 800), 4× Krait 400 @ 2.26 GHz, Adreno 330,
  2 GiB LPDDR3, eMMC 4.5
- Panel JDI `lg,acx467akm-7` 1080×1920 DSI video-mode, TI LM3630A backlight
- Synaptics RMI4 touch; volume keys on PM8941 GPIOs; RGB LED on PM8941 LPG
- BCM4339 combo (Wi-Fi SDIO + BT UART), BCM2079x NFC on I2C
- Cameras: rear **IMX179** 8 MP (CCI0, actuator, EEPROM), front
  **MT9M114** 2.1 MP (CCI1) — *not* OV8825/PN544 as one blog claims
- Audio: WCD9320/Taiko codec on SLIMbus, Maxim headset detect
- Sensors: MPU6515 + AK8963C + BMP280 (behind MPU I2C gate), APDS9930
- Power: TI BQ24192 charger, MAX17048 fuel gauge
- Modem: MDM9x35-family MPSS (LTE Cat 4), GPS via MPSS

## 3. Reference ports — what actually transfers

> **Architecture check (2026-12-14, in response to a query):** do not
> conflate the two Samsung tablets. `../gtaxlwifi` (local) is the
> **SM-T580 `gtaxlwifi`** — Exynos 7870 (4× Cortex-A53), built
> **64-bit**: its `BoardConfig.mk` has `TARGET_ARCH := arm64` and the
> local folder even contains `MindTheGapps-17.0.0-arm64-*.zip`. The
> **SM-T560 `gtelwifi`** in §3.2 is a *different device and a
> different project* (denizkoekden/gtelwifi-mainline, not in
> `../gtaxlwifi`): international SM-T560 = Spreadtrum SC7730SE
> (4× Cortex-A7), whose `BoardConfig.mk` says verbatim
> `# Architecture: 4x Cortex-A7, ARMv7-A only (no AArch64)` /
> `TARGET_ARCH := arm` / `TARGET_ARCH_VARIANT := armv7-a-neon` —
> physically incapable of 64-bit. Confusion source: the US
> **SM-T560NU** is a Snapdragon 410 (arm64-capable) variant that the
> gtelwifi project explicitly excludes ("needs a different port").
> So: gtaxlwifi proves the pattern on arm64; gtelwifi proves it on
> armv7-only, like hammerhead. Both precedents stand.

### 3.1 gtaxlwifi (the inspiration): SM-T580, Exynos 7870, arm64

LineageOS 24.0 on Linux 7.3 stable + board patch series, built on
LineageOS's `device/mainline/common` (and Qcom-common where
applicable). Working: display/touch, Panfrost GPU, Wi-Fi/BT/GPS,
audio, both cameras via TI libcamera, HW video via V4L2 Codec2,
FBE, SELinux enforcing, OTA updates. Boot chain needed a shim
loader (`gtaxl-loader`) because Samsung S-BOOT only loads its own
format; partitions needed a one-time repartition zip because
Samsung's PIT has no `super`/`vbmeta`/`metadata`/`misc`.

Transferable to hammerhead: the *shape* — board kernel patch series
on stable, `device/mainline/common` inheritance, `local_manifest`,
patches to shared projects (`minigbm-upstream`, `tinyhal`,
`v4l2_codec2`, `frameworks/base` hwui stretch, `libpm` thermal),
`TARGET_INITIAL_BRINGUP` flow (permissive SELinux, serial logging,
console-as-root) to first UI.

Not transferable: S-BOOT loader (LG aboot is a normal unlockable
fastboot bootloader — this is *easier*), Panfrost→freedreno,
ath10k→brcmfmac, Exynos MFC video→no Venus on 8974 (§5).

### 3.2 gtelwifi: SM-T560, Spreadtrum SC7730SE, **armv7 only** — the closest precedent

LineageOS 24.0 (Android 17, armv7) on mainline Linux 7.3.1 + 117
patches, for a 4×Cortex-A7 / Mali-400 / 1.5 GiB tablet whose SoC had
essentially *no* upstream support. Working: display, touch, lima
GLES2, Wi-Fi/BT (BCM43430A1), audio, both cameras via libcamera,
sensors, charging, (shallow) suspend, USB, adoptable storage.
Known limits: SELinux permissive (userdebug), standby ~85 mA,
GLES 2.0 only. Its device tree/kernel-config machinery is directly
imitable (details in §6–§7):

- `TARGET_ARCH := arm`, `armv7-a-neon`; full defconfig generated by
  merging `allnoconfig` + board config + LineageOS/AOSP mainline
  fragments **including `CONFIG_ARM-y.config`** (32-bit fragment
  exists in `android_kernel_mainline_configs`), `TARGET_KERNEL_MIXED_MODE := false`
- Boot header **v0**, LZ4 ramdisk, modules in `/vendor/lib/modules`
  loaded by `dlkm_loader_mainline` — no GKI mixed-mode
- `super` spread over existing partitions
  (`androidboot.super_partition=SYSTEM`, metadata on SYSTEM),
  erofs logical partitions — **no GPT repartition needed**
- `TARGET_NO_RECOVERY := true` at first; existing TWRP stays as the
  rescue/flasher and a custom installer zip (static update-binary)
  writes `boot.img` + sparse `super` image raw, with read-back checks
- `PRODUCT_SHIPPING_API_LEVEL := 19` so VINTF's kernel matrix
  requirements are waived for the old-launched device (hammerhead
  was "launched with K" — `product_launched_with_k.mk` in the
  current tree does the same job declaratively)
- `PRODUCT_IS_GO := true`, `TARGET_INITIAL_BRINGUP := true` first,
  then relax piecemeal

Hammerhead starts from a far better place than SC7730SE did:
upstream DTS, panel/touch/Wi-Fi/BT/sensor/charger drivers, and
freedreno-on-a330 all exist. The patch series needed should be
an order of magnitude smaller than 117.

### 3.3 Local data point: `../kern-nexus` (and `../krux-nexus`)

The sibling signer projects run their own Linux userspace on the
3.4 kernel and prove, on real hardware: fbdev display + RMI4 touch +
keys, battery/charging reading, BCM2079x NFC (NCI/ISO-DEP/APDU,
SeedKeeper), and rear-camera QR/entropy (IMX179, AE/AF). Per-subsystem
transferability to a mainline kernel differs sharply:

| kern-nexus piece | How it works on 3.4 | Transfers to mainline? |
|---|---|---|
| Display/touch/keys/charging | fbdev MSM commit, evdev input, power_supply sysfs | **Yes, as a test harness**: interfaces are standard; mainline has the drivers. kern's *bare* variant (kern-as-PID1 on a bare kernel, self-mounting proc/sysfs/dev) is a ready-made Phase-0 userspace to prove display/touch/keys/charging on a mainline kernel without Android (needs `drm_kms_helper.fbdev_emulation` or a DRM-minui path) |
| NFC | "kernel driver is framed transport only, `CONFIG_NFC` off" — NCI implemented in C userspace over a minimal framed char transport to BCM2079x (`status.md` §8) | **Yes**: port the small framed-transport i2c driver to mainline (days–weeks); kern NFC/NCI userspace then runs unchanged as both test harness and (later) Android NFC HAL backend candidate |
| Camera (rear) | `camd.c` drives the 3.4 `camera_v2` stack directly: private ioctls `VIDIOC_MSM_CPP_LOAD_FIRMWARE`, CSIPHY/CSID/VFE/ISPIF cfg, ION buffers, `cpp_firmware_v1_2_0.fw`, register tables in `imx179_regs.h` | **No — code does not transfer.** Mainline has no VFE/CPP stack and no MSM8974 CAMSS. What transfers: the IMX179 register tables, AE/AF controller logic, and project knowledge. The driver work (CAMSS port + sensor driver) remains Phase 3 |
| Camera (front MT9M114) | camd `front` argv path exists but is untested/unsafe (watchdog crash 2026-12-06) | Driver exists upstream; still needs CAMSS |
| GPS | **Not implemented** — kern-nexus is air-gapped by design (no network, no modem) | **No precedent.** Hammerhead GPS is in the MPSS modem (IZat), which crash-loops upstream; GPS is therefore the hardest item on the wanted list, behind the modem work |

So kern-nexus de-risks display/touch/keys/charging/NFC on mainline
raise confidence in the hardware, and gives sensor tables — but it
does not shortcut the camera or GPS driver gaps.

### 3.4 LineageOS mainline infrastructure (23.x → 24.0)

Since LineageOS 23 (Oct 2025, changelog 30) the project ships
inheritable mainline support: `android_device_mainline_common`,
`android_device_mainline_qcom-common`, `android_hardware_mainline_common`,
`android_kernel_mainline_configs`. The qcom-common tree already
covers SoC families msm8916…sm8750 — **not msm8974 yet**, so we'd add
a `soc/msm8974` directory (init rc, properties, audio policy stubs)
following e.g. `soc/msm8953`. It also already knows about lk2nd
(`TARGET_LK2ND_ACTUAL_BOOTIMG_OFFSET`, inline lk2nd build) and
freedreno Mesa (with a legacy-family switch that disables Vulkan —
exactly what a330 needs).

`device/mainline/common` options that map onto hammerhead's gaps:

| Gap | Option |
|---|---|
| No sound card (yet) | `TARGET_AUDIO_HAL=default-aidl` — explicitly "usable on targets without any sound card" |
| No camera (yet) | `TARGET_CAMERA_PROVIDER_HAL=emulated` |
| Suspend broken | `TARGET_SUPPORTS_SUSPEND=false` → `suspend_blocker` |
| No HW video codec | `TARGET_MEDIA_C2_HAL=ffmpeg` (software Codec2) |
| Sensors on IIO | `TARGET_SENSORS_HAL=mainline` / `iio` |
| Health/battery | `TARGET_HEALTH_HAL=default-aidl` (power_supply class) |
| Vibrator/light | glodroid vibrator HAL, lineage light HAL |
| Security | software gatekeeper + default (software) keymint |

Linux 5.4+ is required by Android 16 for eBPF features (LineageOS
targets kernels with 1:1 eBPF backports); a 7.3.y mainline kernel
satisfies this natively — one of the motivations for the port.

## 4. Kernel: what exists upstream for MSM8974/hammerhead

Sources checked: torvalds mainline (hammerhead DTS),
`msm8974-mainline/linux` branch `qcom-msm8974-6.16.y`
(601 commits over v6.16 incl. `92a9442 "ARM: dts: qcom:
msm8974-hammerhead: add support for GPU"`, interconnect/OCMEM
rework, in-kernel sensor-manager), postmarketOS
`device/testing/linux-postmarketos-qcom-msm8974` (6.11.4-msm8974,
`device-lg-hammerhead` depends on `lk2nd-msm8974-lg-hammerhead`),
masneyb's upstreaming record, En Ser Labs' live 6.16.12 hammerhead
page, linux-msm mainline-status for MSM8974.

Upstream hammerhead DTS (`qcom-msm8974-lge-nexus5-hammerhead.dts`)
already contains: display+panel (`lg,acx467akm-7`), RMI4 touch,
LM3630A backlight, BQ24192 charger, MAX17048 fuel gauge,
BCM4339 Wi-Fi (`brcm,bcm4339-fmac`) + BT (`brcm,bcm43438-bt`
binding via btbcm), MPU6515/AK8963/BMP280, APDS9930, PM8941 LPG RGB
LED, volume keys, PWM vibrator, USB, SDHC eMMC, serial console.
GPU node exists in `qcom-msm8974.dtsi` (a3xx, OPP table) — the
msm8974-mainline fork enables it for hammerhead; upstream leaves
the enable to the board file (one-line DTS change or cherry-pick).

Subsystem verdicts (details in §5 table):

- **Display/GPU**: MDP5 KMS + freedreno a3xx upstream since ~5.12;
  En Ser: live, GL via freedreno+Mesa, no blob. GPU DVFS is
  frequency-only upstream (`// iommus` disabled in DTS; 6.16 fork
  adds OCMEM/interconnect work). msm8974 IOMMU instances are the
  subject of a 2026 Qualcomm patch series — not needed for boot.
- **CPU**: SMP + idle states upstream; **no cpufreq OPP table for
  Krait in the DTS**. postmarketOS config has `CONFIG_CPUFREQ_DT=m`
  but nothing to bind to; a Krait OPP/QFPROM-speedbin patch exists
  in the pmos overlay (untested per En Ser). Fixed-frequency boot
  is acceptable for Phase 0/1 (hot, thirsty — see risks).
- **Wi-Fi/BT**: brcmfmac + btbcm upstream; firmware from
  linux-firmware (Cypress) + board NVRAM (postmarketOS ships
  `firmware-lg-hammerhead`). En Ser: wlan0/hci0 live.
- **Sensors/charger/keys/LED/vibrator/USB/eMMC**: upstream, live.
- **ADSP**: `remoteproc_adsp` boots (firmware `adsp.mdt`) —
  needed only if audio/sensors-via-ADSP are pursued; direct-IIO
  sensors work without it.
- **Modem (MPSS)**: DTS enables `remoteproc_mss`, but En Ser
  reports a ~40 s crash-loop (suspected missing BIMC interconnect
  path). **Disable MSS in our DTS for v1** (Wi-Fi model).
- **Suspend**: blocked upstream (USB autosuspend interaction +
  modem wake events). Use `TARGET_SUPPORTS_SUSPEND=false` first.

## 5. Hardware matrix: 3.4 build vs mainline today

| Subsystem | 3.4 build (Android 16) | Mainline 7.3.y (Dec 2026) | Android userspace on mainline |
|---|---|---|---|
| Display/panel/backlight | mdss fb + proprietary HWC | MDP5 KMS, simple-panel — **live** | drm_hwcomposer / drmfb, minigbm-upstream |
| GPU | Adreno blobs + KGSL | freedreno a3xx + Mesa — **live** (freq-only DVFS) | Mesa EGL/GLES; Vulkan **off** (a330); gbm gralloc |
| Touch/keys | RMI4, gpio-keys | RMI4, gpio-keys — live | evdev (input HAL) |
| Wi-Fi | bcmdhd vendor driver | brcmfmac BCM4339 — live | wpa_supplicant/hostapd NL80211 |
| Bluetooth | Bluedroid + vendor fw | btbcm serdev — live | default-aidl BT HAL (HCI) |
| CPU perf | krait cpufreq + perfd | **no OPP/cpufreq table** | perfmgr power HAL needs something to scale; fixed-freq first |
| Suspend | full SoC suspend | **blocked** | suspend_blocker option |
| eMMC/USB/UART | yes | yes — live | gadget HAL (configfs) |
| Battery/charger | yes | bq24192 + max17048 — live | default-aidl health HAL; off-mode charger TBD (minui DRM) |
| Sensors | ADSP SNS + `sensors.qcom` | IIO direct (mpu/ak/bmp/apds) + optional ADSP sensor-mgr in fork | sensors-hal `mainline`/`iio` |
| Vibrator/LED/light | vendor HALs | pwm-vibrator, PM8941 LPG — live | glodroid vibrator, lineage light |
| Audio (speaker/mic/jack) | Taiko WCD9320 + ACDB + `audio.primary.msm8974` | **no codec driver, no LPASS/SLIMbus nodes in DTS** | silent default-aidl HAL for v1 |
| Camera rear IMX179 / front MT9M114 | VFE+CPP fw, mm-qcamera-daemon | **no CAMSS for 8974** (CCI node only); MT9M114 driver exists, **IMX179 driver does not** | emulated camera for v1 |
| HW video enc/dec | Venus + OMX blobs | **no Venus for 8974** (reserved region only) | ffmpeg Codec2 (software) |
| NFC BCM2079x | char driver + NCI lib | **no upstream driver** (no `bcm2079x` in drivers/nfc) | port char driver or defer feature |
| Modem/telephony/SMS | QMI RIL (`libril-qc-qmi-1`) | **MPSS crash-loops; no Android RIL** | omit telephony features (Wi-Fi model) |
| GPS/GNSS | IZat via MPSS | behind MPSS — **absent** | omit (Wi-Fi positioning only) |
| Keymaster/Widevine | TZ firmware + blobs | TrustZone SCM upstream; HALs software | software keymint/gatekeeper, ClearKey DRM |
| HDMI out (SlimPort) | ANX7808 + mdss HDMI | bridge driver upstream, 8974 PLL patch WIP | optional; not a phone requirement |

## 6. Boot chain and partitions

This is where hammerhead is *easier* than gtaxlwifi and *tighter*
than gtelwifi:

- **Bootloader**: stock LG `aboot` is unlockable fastboot. Two
  proven ways to start a mainline kernel (Phase 0 tests both):
  1. Android boot image **v0 + appended DTB** loaded directly by
     aboot (postmarketOS `deviceinfo`: `append_dtb=true`,
     `qcdt=false`, offsets base 0 / kernel 0x8000 / ramdisk
     0x2900000 / second(tags) 0x2700000 — same numbers as the
     current 3.4 `BoardConfig.mk` `--ramdisk_offset/--tags_offset`);
  2. **lk2nd** shim packed into `boot` at 512 KiB offset
     (`lk2nd-msm8974-lg-hammerhead` exists; Lineage qcom-common
     builds lk2nd inline). lk2nd also unlocks newer boot-image
     headers and extlinux-style iteration during development.
  Neither requires touching aboot itself. sboot-style header-cmdline
  dropping (gtelwifi's `CONFIG_CMDLINE` pain) does not apply:
  aboot passes the header cmdline through.
- **Boot partition is 22 MiB.** Current 3.4 boot.img is 8.7 MiB.
  A mainline `zImage` (armv7, most drivers = modules in vendor
  ramdisk/vendor_dlkm... but we have no vendor_boot partition) must
  fit with first-stage ramdisk + `cfg80211`/mmc/dm built-ins
  (gtelwifi precedent: only `cfg80211.ko` in boot modules, rest via
  `dlkm_loader_mainline` from `/vendor/lib/modules`). Expect to
  fight for bytes: LZ4 ramdisk, erofs, minimal first-stage module
  set. If v0+appended-DTB with 22 MiB proves impossible, lk2nd's
  512 KiB-offset layout effectively enlarges the usable boot area.
- **`super` without repartitioning**: follow gtelwifi — make
  `super` span the existing `system` partition (2.45 GiB) and
  optionally `cache` (259 MiB) as a second block device
  (`BOARD_SUPER_PARTITION_BLOCK_DEVICES`, `androidboot.super_partition=SYSTEM`),
  metadata on SYSTEM. Android 17 Go erofs logical partitions
  (system/system_ext/product/vendor) must fit ≈2.7 GiB — tight but
  plausible (gtelwifi's whole super is 1.78 GiB; hammerhead adds
  Mesa/freedreno + firmware). Alternatives if it doesn't fit:
  keep `PRODUCT_COMPRESSED_APEX=true` (gtelwifi had to disable due
  to an apexd race on their slow storage — watch for it), or
  repartition: shrink `userdata` in the GPT by a few GiB for a
  4 GiB `super` (gtaxlwifi-style one-time zip). GPT surgery is
  doable but is a Phase-2 decision, not a Phase-1 blocker.
- **Recovery**: keep the existing TWRP 3.7 in `recovery` for v1
  (it is also what krux/kern use — do not disturb its partition).
  Ship a gtelwifi-style installer zip (static arm update-binary,
  raw-write boot + super with read-back verify) instead of relying
  on recovery to understand dynamic partitions. Build a mainline
  Lineage recovery later (`TARGET_NO_RECOVERY=true` until then;
  22 MiB recovery partition is again tight).
- **AVB**: `BOARD_AVB_ENABLE=false` for v1 (both the current build
  and gtelwifi do this). dm-verity over erofs can come later.

Coordination rule with sibling projects: `krux-nexus`/`kern-nexus`
live in `recovery` and assume `boot` is never written. This project
writes `boot` (+ eventually maybe lk2nd inside it). That does not
conflict — recovery boot path is independent — but any future GPT
repartition **must preserve the recovery partition's offset/size**
(p20, 22 MiB) and the `persist`/`modem`/`fsg` contents. Back up
`persist`, `modem`, `fsg`/`modemst1/2` before any partition work.

## 7. Kernel strategy

Recommended: **upstream stable 7.3.y (latest at build time) +
a small hammerhead patch series**, mirroring gtaxlwifi/gtelwifi
layout (`patches/` applied with `git am`, one repo à la
`linux-exynos7870` / `gtelwifi-mainline`):

1. Base config generated like gtelwifi's `mergecheck.sh`:
   `allnoconfig` → board fragment → `android-base-pre/common` →
   AOSP `android-base` (android17 / b/android-6.12 line) →
   **`CONFIG_ARM-y.config`** (32-bit) → `kernel/mainline/configs`
   `common.config` → board overrides. Round-trip checked with
   LineageOS's `validate_kernel_config.py`.
   Kernel release string should contain `-mainline-`
   (`CONFIG_LOCALVERSION="-mainline-hammerhead"`) so libvintf skips
   the kernel matrix (gtelwifi trick; harmless to keep).
2. Patches to cherry-pick/rebase (in expected order):
   - DTS: enable `&gpu` (from msm8974-mainline 6.16.y `92a9442`),
     **disable `remoteproc_mss`** for v1, NFC node stub (disabled
     until driver exists), `androidboot.boot_devices` path for
     `msm_sdcc.1` (first-stage init block-device naming; current
     3.4 cmdline already uses it), console `ttyMSM0` naming
     (mainline serial driver name differs from 3.4's `ttyHSL0` —
     init/ueventd expectations must be checked);
   - CPUfreq: rebase the pmos-overlay Krait OPP/QFPROM patch
     (Phase 2; verify on hardware — En Ser's attempt hung boot via
     krait-cc, so treat carefully);
   - Anything in msm8974-mainline that hammerhead needs and
     upstream lacks at 7.3 (interconnect/OCMEM fixes, sensor-mgr
     if we ever want ADSP sensors): cherry-pick list maintained
     per-patch, not a fork-merge;
   - Phase 3+: CAMSS-for-8974 RFC series (Luca Weiss 2022) rebased
     onto 7.3 + the 2026 Qualcomm msm8974-IOMMU series; IMX179
     V4L2 driver (write/port — register tables from the 3.4
     downstream sensor file, as gtelwifi did with `camtables.py`);
     WCD9320 codec (coordinate with postmarketOS metaissue
     `linux-postmarketos#3` and the Lumia 1520 effort — do not
     start solo); BCM2079x NFC char-driver port (3.4
     `bcm2079x-i2c.c` ABI is small; ThinkPad DKMS driver is a
     second reference).
3. Modules: critical drivers built-in or in first-stage ramdisk
   (`cfg80211`, `brcmfmac` + `brcmfmac-cyw` ordering lesson from
   gtelwifi, `btbcm`/`hci_uart`, fuel gauge + charger for recovery).
   Everything else in `/vendor/lib/modules`, loaded by
   `dlkm_loader_mainline` (mainline-common default).
   `BOARD_VENDOR_KERNEL_MODULES_OPTIONS_FILE` for the brcmfmac
   firmware-supplicant workaround if it reproduces (BCM4339 +
   wpa_supplicant — test in Phase 1).

AI-assistance disclosure: both reference ports were developed with
LLM assistance and say so (`Assisted-by:` trailers per LineageOS
charter and kernel `coding-assistants.rst`). Follow the same
practice here.

## 8. Userspace/device-tree strategy (Phase 1 sketch)

New device tree `device/lge/hammerhead-mainline` (keep codename
`hammerhead`; product `lineage_hammerhead`), inheriting:

```
BoardConfig:  device/mainline/common + mainline/qcom-common (new soc/msm8974)
Product:      mainline_common.mk, PRODUCT_IS_GO=true,
              common_mini_go_phone heritage from acroreiser tree
```

Key settings (following gtelwifi's hard-won list):

- `TARGET_ARCH=arm`, `armv7-a-neon`, `TARGET_CPU_VARIANT=krait`
- `TARGET_INITIAL_BRINGUP=true` first (permissive SELinux,
  `androidboot.selinux=permissive`, panic=-1, boot_devices=any),
  then remove flags one by one; `TARGET_SUPPORTS_SUSPEND=false`
  until suspend works; `TARGET_CONSOLE_AS_ROOT` only if useful
- Graphics: Mesa `freedreno` gallium, **no Vulkan drivers**,
  `minigbm-upstream` (platform `all_arm` or `generic` — gtaxlwifi
  uses `all_arm`, gtelwifi `generic`; test which binds a330
  buffers), composer `drm_hwcomposer` first, `drmfb-composer`
  fallback (the allocator/composer card-mismatch failure gtelwifi
  hit with lima is the known risk here — with freedreno, GBM
  should align GPU and KMS on the same DRM card, so prospects are
  better); keep gtaxlwifi's `frameworks/base` hwui-stretch patch
  in pocket for the 1080p a330 fill-rate problem
- Audio: `default-aidl` silent HAL (no sound card), no
  `android.hardware.audio.low_latency` feature claiming a card;
  revisit only with a WCD9320 driver
- Camera: emulated provider; no camera feature flags
- Sensors: `mainline` HAL with IIO backend list limited to the
  real sensors (mpu6515 accel/gyro, ak8963 compass via i2c-gate,
  bmp280 pressure, apds9930 prox/light); orientation from DTS
  `mount-matrix`
- Media: `ffmpeg` Codec2; ClearKey DRM; no Widevine L3 claim
  (would need TZ HAL work — gtaxlwifi got it via a software path,
  hammerhead's old `liboemcrypto` blob is 3.4-bound)
- Telephony/GPS/NFC features: absent in v1 (no feature XMLs, no
  RIL/GNSS HALs); Wi-Fi + BT feature XMLs present
- `PRODUCT_SHIPPING_API_LEVEL` waiving kernel VINTF matrix as in
  §3.2; `PRODUCT_COMPRESSED_APEX` — start `true`, flip if the
  apexd/ueventd race appears (costs ~250 MiB in super if flipped)
- SELinux: mainline-common + qcom-common vendor policy + minimal
  device policy; ship Phase 1 permissive/userdebug only. Enforcing
  is a named Phase-2 milestone (gtaxlwifi proves it's attainable;
  gtelwifi proves permissive is the usual stopping point)
- Properties/perf from acroreiser tree worth keeping: SF/HWUI
  tuning for slow GPU (`debug.sf.*`, `ro.sf.disable_*blurs*`),
  Go heap sizes, `ro.opengles.version=196608` if Mesa a330
  reports GLES 3.0 (fallback 131072 = 2.0)

## 9. Build host — the non-technical blocker

gtaxlwifi's `SETUP.md` (same LineageOS 24 tree size): **32 GiB RAM
(+extra swap; analysis step alone >42 GiB RAM+swap) and 300 GiB
fast disk**. This host, measured 2026-12-14: **15 GiB RAM, 8 GiB
swap, 43 GiB free disk, 4 cores**. A full `repo sync` + `m` will
not run here.

Options, in order of preference:

1. Kernel-only Phase 0/1-spike on this host (fits easily:
   armv7 kernel build is minutes-to-tens-of-minutes), full Android
   build on a bigger machine/disk (external NVMe enclosure, spare
   desktop, or cloud builder with ≥32 GiB);
2. Add a large swapfile (≥32 GiB) + external SSD for the tree/out
   and accept slow builds with `-j4`;
3. CI with self-hosted runner on proper hardware.

Phase 0 is deliberately host-sized so no procurement blocks the
first milestone.

## 10. Phased plan and effort estimates

Estimates are for one developer with the device + UART cable in
hand, part-time. Calendar time for the reference ports was months;
the ranges below assume reuse as described, not green-field driver
work (except where noted).

### Phase 0 — kernel feasibility (~days–weeks) [this host is enough] ← current phase

Owner decision (2026-12-14): *building actual Android is a later
phase; currently we are mostly checking kernel and feasibility.*
So Phase 0 is expanded from "boots" to a per-subsystem probe,
still with **no Android build and no partition writes**.
Second decision same day: **postmarketOS is an acceptable
vehicle before/instead of Android** if it simplifies the kernel
port — it does, see step 0:

0. **postmarketOS baseline first (recommended vehicle).** A
   maintained device package already exists:
   `device/testing/device-lg-hammerhead` (arch armv7; depends on
   `linux-postmarketos-qcom-msm8974` 6.11.4-msm8974 from
   msm8974-mainline, `lk2nd-msm8974-lg-hammerhead`, `soc-qcom-msm8974`,
   firmware packages for Wi-Fi/GPU/ADSP/modem/BT). `pmbootstrap`
   builds this on the current host (far lighter than LineageOS)
   and its boot-deploy/lk2nd flow answers the §6 boot question
   with existing tooling instead of hand-rolled mkbootimg. Use it
   as the probe userspace for steps 3–7 below (shell/SSH over USB,
   Weston/Phosh or console UI, `bluetoothctl`, IIO sysfs), and as
   the patch-development tree: patches that prove out here (NFC
   transport, cpufreq OPP, MSS behaviour, CAMSS build) carry
   forward to the 7.3.y Android kernel unchanged in spirit.
   Caveat: pmos kernel is 6.11.4-msm8974 today, not 7.3.y — treat
   it as the bring-up vehicle, not the final kernel version;
   msm8974-mainline also carries a 6.16.y branch for closer-to-7.3
   work. If postmarketOS turns out to be wanted as the end state,
   this step is the product, not just a stepping stone.
1. Build 7.3.y (+ msm8974-mainline hammerhead DTS cherry-picks:
   GPU enable, MSS disable) with a merged Android config (§7.1).
2. Boot methods test, **no partition writes**: `fastboot boot`
   boot.img v0/appended-DTB from stock aboot; if refused, lk2nd
   `fastboot boot lk2nd.img` + its boot partition flow.
3. Success criteria: serial/UART console (`ttyMSM0`) or USB gadget
   shell; `dmesg` shows panel, RMI4, sdhc, USB, fuel gauge;
   fbcon on 1080×1920. Rescue initramfs à la gtelwifi `buildkit`
   (USB network + serial shell) if Android ramdisk is premature.
   Record: exact cmdline (`msm.vram` carveout params pmos needed
   historically may be obsolete with mainline MDP5 — test),
   boot-device naming for first-stage init.
4. **Subsystem probes** with a minimal Linux userspace (rescue
   initramfs shell, or kern-nexus *bare* variant as PID1 per §3.3):
   display/touch/keys, battery/charger sysfs, IIO sensors,
   brcmfmac Wi-Fi association test, BT HCI init, USB gadget.
5. **NFC probe**: port kern's framed-transport BCM2079x driver to
   the 7.3 tree (small i2c char/misc driver + DTS node on the
   right BLSP I2C bus, 3.4 DTS `bcm2079x@77` as reference), then
   run kern's NFC userspace (or a minimal NCI ping) against it.
   Pass = chip responds to CORE_RESET framing.
6. **Camera probe (paper + build only, no hardware risk)**:
   attempt to build the CAMSS-8974 RFC series + a stub IMX179
   driver against 7.3 in-tree; record what breaks. Hardware
   bring-up is Phase 3 — kern's camd cannot be reused (§3.3), and
   its front-camera path is already known-unsafe on 3.4; do not
   poke sensors before CAMSS exists.
7. **GPS/modem probe**: with MSS *disabled* by default, one
   controlled experiment enabling `remoteproc_mss` on 7.3.y to
   check whether the 6.16-era ~40 s crash-loop persists (recent
   interconnect/rpmpd work in the 6.16 fork may have changed it).
   GPS verdict gates on this: no MPSS ⇒ no IZat GPS on mainline.

Exit: mainline kernel demonstrably boots this board via fastboot,
each wanted subsystem has a tested yes/no with evidence, and the
Phase 1 (Android build) go/no-go is informed — especially the
camera (CAMSS rebase cost) and GPS (MPSS) verdicts.

### Phase 1 — Android to first UI (~2–6 weeks)

1. `repo sync` lineage-24.0 + local manifest:
   `device/mainline/common`, `device/mainline/qcom-common`
   (+ our `soc/msm8974`), `hardware/mainline/common`,
   `kernel/mainline/configs`, `external/minigbm-upstream`,
   `external/drm_hwcomposer-upstream`, `external/mesa`,
   `external/linux-firmware-mainline`, `vendor/mainline`,
   alsa/tinyhal (only if audio attempted), libcamera only if
   camera attempted — v1 needs none of the last three.
2. Device tree per §8; kernel repo from §7 patch series;
   config merge script/checks.
3. Installer zip (gtelwifi pattern): static update-binary writes
   `boot.img` + `super` image to SYSTEM(+CACHE); existing TWRP
   sideloads it. First boot permissive + bring-up flags.
4. Iterate on first-stage init (super discovery, modules load
   order, brcmfmac firmware/NVRAM from linux-firmware +
   `firmware-lg-hammerhead` package contents), allocator/composer
   pairing, Wi-Fi association, BT discovery, sensors HAL list,
   health HAL vs bq24192/max17048, charging (incl. off-mode if
   cheap), USB gadget (adb/MTP).
5. Success criteria: boots to setup wizard/launcher with HWUI on
   freedreno, touch works, Wi-Fi associates, `adb shell` works,
   battery % sane, 30 min stability soak.

### Phase 2 — daily-usable polish (~weeks, parallelizable)

- SELinux enforcing (device sepolicy; currently the biggest
  known-unknown after graphics)
- cpufreq Krait OPP patch verification; thermal via libpm;
  power HAL perfmgr touch-boost (gtelwifi pattern)
- Suspend: investigate with MSS disabled (En Ser's blockers were
  USB autosuspend + modem wakes; with modem off and
  `TARGET_SUPPORTS_SUSPEND=true`, retest; gtelwifi got shallow
  suspend on a much worse SoC)
- Lineage recovery on mainline kernel (or TWRP built on mainline
  kernel, gtelwifi `twrp/` pattern) replacing the installer-zip
  workflow; OTA via recovery
- FBE on userdata (test; fall back to unencrypted + documented)
- Off-mode charging animation path (charger minui over DRM)
- NFC: port BCM2079x char driver + reuse Broadcom NCI HAL with
  new sepolicy (self-contained, ~days–weeks) — do before camera

### Phase 3 — stretch hardware (months each, separately scoped)

- Camera: rebase CAMSS-8974 RFC + IOMMU series to 7.3, write
  IMX179 driver, libcamera pipeline (software ISP), Android
  provider via TI libcamera branch (gtaxlwifi pattern). Front
  MT9M114 may come along first (driver exists).
- Audio: join/coordinate upstream efforts (postmarketOS
  metaissue, Lumia 1520 SLIMbus work). Scope: WA
  Slimbus NGD + WCD9320 regmap codec + msm8974 machine +
  ADSP/Q6 routing + UCM profile + tinyhal/mainline audio HAL.
  Do not estimate without a dedicated spike.
- Modem/GPS: revisit only if MPSS crash-loop root cause (BIMC
  interconnect) lands upstream; Android RIL on QRTR/QMI would be
  a fresh project (ofono/libqmi knowledge gap). Voice likely
  out of scope permanently; data-only via QMI WWAN is the
  conceivable subset.

## 11. Risks

| Risk | Impact | Mitigation |
|---|---|---|
| Build host too small (§9) | No full build locally | Phase 0 kernel-only here; external builder for Phase 1 |
| Gralloc/composer card mismatch on freedreno (gtelwifi/lima lesson) | Black screen despite working DRM | Start drmfb-composer fallback ready; minigbm platform variants; Wayland/X11 pmos sanity check first |
| 22 MiB boot / 2.45 GiB system partition sizes | Images don't fit | v0 header, LZ4, modules in vendor, erofs; super over SYSTEM+CACHE; repartition userdata only if forced (preserve recovery p20) |
| No cpufreq/suspend | Hot, battery-draining device; Android power stats unhappy | suspend_blocker; screen-off acceptable v1; cpufreq patch Phase 2 |
| MSS crash-loop if enabled | Wake loops, dead battery | DTS-disable remoteproc_mss in v1 (Wi-Fi model, like reference device) |
| SELinux enforcing work | Stuck permissive | Accept for bring-up (userdebug, no secrets on device); enforce as Phase-2 gate before any daily use |
| Android 17 armv7 long-tail breakage (gnss/camera/analytics patches in mainline-common assume arm64 in spots) | Build failures | gtelwifi already paid this tax on 24.0 — copy its patch list; fallback target 23.2 (proven arm build, current tree) |
| bricking via partition writes | Loss of device | aboot/fastboot always reachable (VolDown+Power); back up persist/modem/fsg + both 3.4 images first; Phase 0 writes nothing; installer does read-back verify |
| Upstream churn (CAMSS/IOMMU series in flight, msm8974-mainline rebases) | Patch conflicts | Pin stable 7.3.y; keep patch series minimal and `git am`-clean like references |

## 12. Does Android 17 support armv7 at all? (checked 2026-12-14)

**Yes — at the OS/build level, with caveats.** Evidence, strongest first:

1. **AOSP/LineageOS 24 build system still defines arm32 products.**
   `LineageOS/android_build` branch `lineage-24.0` contains
   `target/product/aosp_arm.mk` ("AOSP on ARM32", ARM 32-bit
   userspace GSI product) and `target/board/module_arm/BoardConfig.mk`
   with `TARGET_ARCH := arm`, `armv7-a-neon`, `armeabi-v7a`.
   Caveat: the *GSI* `aosp_arm` assumes a 64-bit-binder device
   (64-bit kernel + 32-bit userspace). Hammerhead is the other
   combination — 32-bit kernel + 32-bit binder — which is a
   *device* build configuration, not a GSI one (see point 3).
2. **Android 17 CDD still specifies 32-bit-only handhelds.**
   §7.6.1: "If Handheld device implementations declare support of
   only a 32-bit ABI: memory MUST be at least 896 MB (FHD) / 1344 MB
   (QHD)", and devices with 2–4 GB are strongly recommended to be
   32-bit-only. Hammerhead (2 GB, FHD) fits the 32-bit category.
   (Claims circulating that "Android 16/17 dropped 32-bit support"
   refer to app-distribution/Play requirements — apps targeting
   API 37 must ship 64-bit libraries for Play — not to OS builds
   for 32-bit devices. A 32-bit-only OS simply cannot install
   64-bit-only apps, as the gtelwifi and karnak notes both say.)
3. **Real LineageOS 24 (Android 17) armv7 devices run today** —
   unofficial, which is itself a caveat (no official LineageOS
   24.0 arm-only device was found):
   - **gtelwifi SM-T560** (mainline 7.3.1, §3.2): built and booted,
     display/touch/lima/Wi-Fi/BT/audio/cameras/sensors/suspend;
     limitations documented (permissive SELinux, GLES2).
   - **karnak Fire HD 8 (2018)** (vendor kernel): unofficial
     LineageOS 24.0 releases through Dec 2026 — display, touch,
     Wi-Fi, BT + audio, cameras, speaker/mic, sensors, charging,
     HW video decode all reported working; uses
     `MindTheGapps-17-arm`. This proves Android 17 armv7 userspace
     on a **32-bit kernel** end-to-end, independent of mainline.
   - Locally, the current acroreiser **23.2 (Android 16) arm**
     build proves the previous version; 24.0's arm deltas are
     covered by the two devices above.
4. **Kernel configs for ARM exist in the 24.0 mainline config
   repo**: `fragments/android-base-conditional/CONFIG_ARM-y.config`
   (`CONFIG_AEABI=y` etc.) in
   `LineageOS/android_kernel_mainline_configs` lineage-24.0.
   There is no ready-made arm `gki_defconfig` (arm64/x86 only) —
   arm devices use a full defconfig merged from fragments
   (gtelwifi method, §7).

Conclusion: Android 17 / LineageOS 24 on armv7 is a supported
build configuration that real devices ship, albeit unofficially
and with a shrinking app ecosystem (64-bit-only apps won't
install; Go profile + 2 GB RAM is the right form factor). It is
not a reason to block the hammerhead Android phase — but it must
be re-verified at build time on the actual 24.0 tree, because
"unsupported but builds" configurations lose components silently
(the gtelwifi patch list is the map of where that already bit).

## 13. Options to proceed, and the gtaxlwifi method mapped

### 13.1 What gtaxlwifi demonstrates as a method

The SM-T580 port is best read as a template to copy mechanically,
not just as existence proof:

| gtaxlwifi method element | What they did | Hammerhead mapping |
|---|---|---|
| Kernel | Pristine stable (7.3) + board commits in a dedicated fork (`linux-exynos7870`, branch per board) | 7.3.y + `linux-msm8974-hammerhead` patch series; cherry-pick from msm8974-mainline instead of forking upstream wholesale |
| Userspace base | LineageOS `device/mainline/common` inheritance, options selected per gap (audio/camera/graphics…) | Same + `mainline/qcom-common` new `soc/msm8974` |
| Bootloader inflexibility | Custom loader (`gtaxl-loader`) only because Samsung S-BOOT cannot load a normal boot image | Not needed: stock LG aboot loads boot.img v0+appended-DTB, or lk2nd shim in `boot` (already supported for hammerhead) |
| Partitions | One-time repartition zip (adds `super`/`vbmeta`/`metadata`/`misc` inside factory SYSTEM+USERDATA) | Avoid initially: `super` over existing SYSTEM(+CACHE) per gtelwifi; repartition userdata only if size forces it |
| Shared-project fixes | Small published patch series per project (`patches/`, applied with `git am`): minigbm, tinyhal, v4l2_codec2, mesa, frameworks/base, libpm, Aperture | Expect: minigbm (arm platform flag), mesa (a3xx quirks), maybe frameworks/base hwui stretch, libpm thermal. tinyhal/v4l2_codec2/Aperture only if audio/Venus/camera are attempted |
| Proprietary files | Inventoried with public source + SHA-1 per file, fetched by `extract-files.py` | Firmware-only list (§2): a330_pfp/pm4, adsp/modem (if enabled), bcm2079x NCD, Wi-Fi/BT via linux-firmware |
| Release/install safety | Signed OTA, separate boot/recovery images, download mode never touched as rescue path | fastboot/aboot is our rescue path; installer zip with read-back verify; never overwrite recovery (krux/kern live there) |

### 13.2 Options

**Option A — postmarketOS-first kernel validation (recommended immediate step).**
Build `device-lg-hammerhead` (testing) with pmbootstrap on this
host; boot it (lk2nd flow); probe display/touch/Wi-Fi/BT/sensors/
charging/USB; develop the NFC transport port and cpufreq/MSS
experiments on the pmos/msm8974-mainline kernel tree.
*Pros:* fits this host today; maintained device package, firmware
packages, GUI/shell test tools; answers "does mainline boot *this*
unit" in days; patches carry forward. *Cons:* pmos kernel is
6.11.4-msm8974, not final 7.3.y (rebase later); pmos doesn't solve
camera/NFC/GPS either — same driver gaps, just a better vehicle
for finding that out. *End state if we stop here:* a usable
mainline-Linux phone (Phosh/console), no Android.

**Option B — own 7.3.y kernel series + rescue userspace, gtelwifi-style (no pmos).**
Upstream stable + cherry-picked hammerhead patches, merged
Android config from day one, rescue initramfs (USB-net/serial
shell) or kern-nexus bare as PID1 test harness.
*Pros:* lands directly on the final kernel version/config the
Android phase needs. *Cons:* more upfront tooling (config merge
scripting, boot image packing, rescue rootfs) before first boot;
no maintained firmware packaging to lean on.

**Option C — Android-first buildability spike.**
Skeleton `hammerhead-mainline` device tree on mainline-common,
`TARGET_INITIAL_BRINGUP`, build LineageOS 24 arm end-to-end on a
big host (or as a one-off cloud build), boot with the simplest
kernel that reaches init.
*Pros:* de-risks the Android-17-arm long tail (graphics stack,
sepolicy, VINTF) and §12's caveats earliest. *Cons:* needs the
§9 host (32 GiB/300 GiB) now, slow iteration, and may burn weeks
before anyone knows whether the kernel boots this board — the
risk A/B retire first. Sensible only if a big builder is already
available.

**Option D — hybrid sequence A → B → C (recommended overall).**
A for boot+probes (days–weeks), B to land the 7.3.y Android-config
kernel series with NFC/cpufreq fixes proven, C when a builder is
available. Each stage has an exit verdict (boot? NFC? MSS/camera?
builds? boots Android?) and stopping after A or B still leaves a
usable mainline system. This is the §10 phase plan with pmos as
step 0.

**Option E — mainline kernel, non-Android end state.**
postmarketOS (A) or kern-nexus *bare* on mainline as the product.
*Pros:* matches the local signer projects' model; pmos may be
the better phone OS than a strained Android 17 arm build.
*Cons:* gives up Android app compatibility entirely.

Option F (status quo): stay on 3.4 builds (current Android 16
zip, krux/kern signers) — zero risk, zero kernel future.

**Option G — kern-first pivot (owner-proposed 2026-12-14, recommended immediate path).**
Instead of Android parity, first replace the kernel *under
kern-nexus*. The bare variant already is a kernel+initramfs image
whose `/init` is the kern binary itself (PID1 mounts proc/sysfs/
devtmpfs, Vol+ start gate, cache-partition persistence, serial
shell, modem/LPASS/Venus compiled out, power-off RAM wipe via the
`0x100F0000` marker + IMEM reboot reason). Swapping its 3.4
"experiment kernel" for a mainline kernel is a far smaller surface
than Android:

| Surface | Android path (C) | kern-first path (G) |
|---|---|---|
| Userspace | init + ~20 HALs + framework | One static binary, already working/host-tested |
| Graphics | Mesa/minigbm/composer pairing, Vulkan-off quirks | None needed: fbdev emulation on MDP5 KMS; BSP flush rework in `bsp_nexus5.c` (replace Qualcomm `MSMFB_DISPLAY_COMMIT` with standard `FBIOPAN_DISPLAY`/DRM pageflip — the fallback ioctl already exists in the code) |
| Wi-Fi/BT/modem/GPU/suspend/cpufreq | All in scope | All compiled out by design (air-gap); fixed-freq, no suspend needed for a boot-work-poweroff signer |
| Boot/updates | super/dm-verity/OTA/recovery rebuild | Existing bare-image flow (`scripts/build-image-bare.sh`, `bootimg.py`); `fastboot boot` dev loop unchanged; recovery partition untouched until proven |
| NFC | New HAL glue | Port kern's framed-transport driver (small); kern NCI/SeedKeeper userspace unchanged |
| Power/storage | health HAL etc. | Direct sysfs/ext2-on-cache, as today |
| **Camera** | CAMSS port needed | **Same CAMSS port needed — the one hard blocker (below)** |
| RAM wipe | n/a | Port the marker/IMEM wipe (bounded, code exists for 3.4) |

**The honest caveat:** kern's camera is its most 3.4-bound part —
in-process `camd` drives private `camera_v2` ioctls
(`VIDIOC_MSM_CPP_*`, CSIPHY/CSID/VFE/ISPIF), ION buffers and the
CPP firmware servant. None of that exists on mainline, so a
mainline kern v1 has **no QR scanning and no camera entropy**
(its two camera flows) until the CAMSS-8974 work (§10 Phase 3)
lands. It can still: boot, display UI, touch/keys, manual seed
entry, NFC SeedKeeper flows, and (dev builds) PSBT transfer over
USB ACM/serial. That is a degraded signer, not a shippable
replacement — the 3.4 kern remains production until camera parity.

**Verdict on the pivot:** yes, do kern-first. It retires, in
order: boot chain, display/touch/keys, NFC transport, power/
storage and the wipe on a current kernel, with fast iteration
(no 300 GiB build, no HAL interaction matrix) — and every piece
proven is reused verbatim by the later Android phase. It also
isolates the programme's true critical path: camera (CAMSS +
IMX179 driver), which blocks kern QR *and* Android camera alike,
plus GPS/modem behind it. postmarketOS (Option A) remains a
useful parallel vehicle for the things kern intentionally
doesn't use (Wi-Fi/BT/GPU), but is no longer on the critical path.

Sequencing within G:

- **K1 (camera-less dev variant):** mainline kernel (7.3.y series
  per §7, or pmos 6.11.4 tree as a shortcut for the first boot)
  + kern bare userspace with BSP display rework + NFC transport
  port + wipe port. Exit: boots to kern UI via `fastboot boot`,
  touch/keys work, SeedKeeper NFC flow works, power-off wipe
  trace on serial matches the 3.4 build's.
- **K2 (camera):** CAMSS-8974 RFC rebase assessment on the same
  kernel (§10 Phase 0 step 6 becomes K2's starting point);
  reuse `imx179_regs.h` tables + AE/AF bridge logic behind a new
  V4L2 camd backend. Exit: QR scan + entropy preview on mainline.
- Only then **C** (Android device tree/build) reusing the proven
  kernel series, with display/NFC/power drivers already validated
  under kern.

## 14. Decisions recorded 2026-12-14 (and remaining open points)

Recorded by the project owner:

1. **Android target: LineageOS 24 / Android 17** on kernel 7.3.y.
2. **Wanted hardware scope includes Camera, NFC and GPS** in
   addition to display/touch/GPU/Wi-Fi/BT/sensors/charging/USB,
   citing `kern-nexus` as precedent — with the §3.3 caveats:
   NFC transfers (port the framed transport), camera does not
   (kern camd is bound to the 3.4 VFE/CPP stack; CAMSS port
   required), GPS has no kern precedent (air-gapped design) and
   depends on the MPSS modem. These three are therefore explicit
   Phase-0 probe items (§10), and their verdicts may force a
   scope re-cut before Phase 1.
3. **Current phase is kernel feasibility only**; building actual
   Android is a later phase. No big build host needed yet (§9
   applies when Phase 1 starts).
4. **postmarketOS is acceptable before/instead of Android** as
   the kernel bring-up vehicle (Phase 0 step 0) — and possibly
   as the end state for kernel testing/probing.

Still open:

4. Contact the r/androidafterlife author (claim in §1) — if their
   tree exists, Phase 1 may collapse into a review/port exercise.
5. Microphone/speaker (WCD9320 audio) was not on the wanted list;
   confirm whether silent v1 remains acceptable, since audio is
   the one remaining no-driver subsystem besides camera/modem.

## 15. K1 gap analysis: kern needs vs postmarketOS 6.11.4 kernel

*(Base decision updated 2026-12-14: K1 starts from
msm8974-mainline's default `qcom-msm8974-6.16.y` branch —
local branch `hammerhead/6.16` in `linux/` — rather than the
6.11.4 tag; the 6.11.4 config below remains the symbol-level
reference, and the gaps transfer with only config regeneration.)*

Checked against `config-postmarketos-qcom-msm8974.armv7`
(pmos `linux-postmarketos-qcom-msm8974` 6.11.4-msm8974) and
kern-nexus `components/nexus5/{bare_init,bsp_nexus5,main_nexus5}.c`.
Camera excluded per scope (K2).

### Present and usable in 6.11.4 (=y, verified in config)

`DRM_FBDEV_EMULATION`, `FB`, `DEVTMPFS`, `SERIAL_MSM_CONSOLE`,
`MMC_SDHCI_MSM`, `I2C_QUP`, `INPUT_EVDEV`, `BACKLIGHT_LM3630A`,
`CHARGER_BQ24190`, `RTC_DRV_PM8XXX`, `POWER_RESET_QCOM_PON`,
`INPUT_PM8XXX_VIBRATOR`, `USB_GADGET` + `USB_CONFIGFS` +
`USB_CONFIGFS_ACM`, `EXT4_FS`, `EXTCON`, `RMI4_F11/F12`.
Missing watchdog symbol = QCOM watchdog off (good: nothing to feed).
`MEDIA_SUPPORT`/`NFC`/`SLIMBUS` off (camera/audio/NFC-subsystem —
kern needs none of those frameworks).

### Missing — code to write (version-independent)

| Item | Notes |
|---|---|
| **NFC BCM2079x framed-transport driver** | No driver upstream at any version. Port kern's 3.4 driver as a small mainline misc/i2c char driver + DTS node (`bcm2079x@77` on the BLSP I2C bus from the 3.4 DTS); kern's NCI userspace unchanged. Firmware `.ncd` via `request_firmware` from initramfs `/lib/firmware` (bare image already embeds firmware files + servant; direct loading from initramfs needs no servant) |
| **RAM wipe** | Port marker (`0x100F0000` persistent-RAM tail) + IMEM reboot-reason write + mem-init wipe hook from 3.4 `wipe.c` to mainline mm/reboot paths. Bounded; serial trace must match 3.4 behaviour |
| **configfs ACM gadget setup in bare_init** *(optional for K1)* | Kernel support exists (`CONFIGFS_ACM=y`); kern bare_init drives the legacy `/sys/class/android_usb/android0/*` gadget which mainline removed. Port = mount configfs, create `acm` function, bind UDC (precedent: pmos/Android init). UART shell works without it (see §16) |

### Present but modular — must flip to =y for kern bare

kern-as-PID1 has no module loader (3.4 bare kernel is built-in via
keep-lists). pmos config builds these as modules for its initramfs:
`RMI4_CORE`, `RMI4_I2C` (touch), `INPUT_PM8941_PWRKEY` (power key),
`BATTERY_MAX17040` (fuel gauge). `LEDS_QCOM_LPG=m` → `=y` if LED
use is wanted. Pure config work — but note this is why booting the
*stock pmos kernel image* under kern bare won't quite work:
touch/powerkey/fuel-gauge must be built in, i.e. we build our own
kernel from the pmos tag with a kern profile (same
`apply-defconfig.py` mechanism kern already uses), not flash pmos's.

Also enable: `EXT2_FS` (kern formats cache as ext2; the ext4 driver
may mount it, but enable cleanly rather than rely on that).

### Userspace adaptations in kern BSP (same on 6.11 and 7.3)

All are runtime-fallback shaped so one binary can boot both kernels:

- **Serial**: `/dev/ttyHSL0` hardcoded in `bare_init.c:948` (also
  `bsp_nexus5.c`, `main_nexus5.c`, `reboot_bootloader.c`,
  `device_verify.c`) → try `ttyMSM0` too (mainline `SERIAL_MSM`).
- **Input nodes**: hardcoded event0=power, event1=touch,
  event2=keys (`main_nexus5.c:123`, `bsp_nexus5.c:37`) → discover
  by `/sys/class/input/event*/device/name` (enumeration order
  differs on mainline).
- **Display**: `/dev/graphics/fb0` path already bridged in
  `bare_init.c:1616` (symlink from `/dev/fb0`) — no change needed.
  `MSMFB_DISPLAY_COMMIT` ioctl (`bsp_nexus5.c:140`) doesn't exist
  on mainline → use the existing `FBIOPAN_DISPLAY` path for every
  flush (fbdev emulation implements pan_display).
- **sysfs names**: battery paths (`power_supply/battery/*`,
  `power_supply/usb/online`) and backlight
  (`/sys/class/backlight/lm3630/*` vs existing
  `/sys/class/leds/lcd-backlight/*` usage) → probe actual mainline
  names on first boot via the shell and add fallbacks
  (`max17048`, `bq24192` are the likely mainline supply names).

### Extra work: 6.11.4 → 7.3.y parity

- **Kernel rebase**: DTS (upstream 7.3 hammerhead DTS exists;
  kern needs no GPU node), NFC driver (misc/i2c APIs stable —
  hours–days), wipe port (mm-init/reboot hooks — similar shape),
  config regeneration from the pmos 6.11 config (symbol churn
  across 9 releases, but the kern subset is ~30 symbols — days,
  via the merge-check process of §7).
- **Userspace**: kern static binary is unchanged (syscall ABI
  stable); only the probe matrix reruns.
- **Risks specific to 7.3**: fbdev-emulation changes (shmem
  backing landed across 6.11–6.13 era; check
  `DRM_FBDEV_LEAK_PHYS_SMEM`-style options), otherwise RMI4/
  power_supply/input drivers are stable.
- **Estimate**: K1 on the pmos 6.11.4 tree ≈ 1.5–3 weeks
  part-time (boot cycles dominate: config flips, BSP fallbacks,
  NFC port, wipe port). Delta to 7.3.y parity ≈ +1 week
  (~30–50%). Starting directly on 7.3.y likely costs 2–4 weeks
  total and loses pmos's known-good boot baseline — worse
  debugging conditions for not much gain. **Recommendation:
  prove K1 on 6.11.4-msm8974 first, then rebase the same patches
  to 7.3.y while the userspace stays frozen.**

## 16. Dev CLI sufficiency; recovery/TWRP variant on mainline?

**UART/ACM CLI: yes for K1.** Bare dev builds carry a native
shell (help/version/status/verify/wipeflash/ls/ps/stack/sh/cat/
touch/reboot/poweroff/relaunch) plus a busybox sub-shell —
enough to inspect `/sys`/`/dev`/dmesg-equivalent kmsg, mount the
cache partition, probe the NFC node, and run the existing
`uart_exec.py`/`push-kern.py` workflows. Limits: 115200-baud UART
is slow for framebuffer dumps; the configfs ACM port (§15) is the
cheap upgrade and only optional. Release bare builds have no
shell by design — that's the shipped posture, unchanged.

**Recovery (TWRP) variant: keep on 3.4 only.** Inspected the
actual TWRP image (`twrp-3.7.0_9-HH.R.17-*.img`, ramdisk unpacked):

- `sbin/recovery` is an Android 9 (API 28) dynamically-linked
  binary (`/sbin/linker`), and its `init.rc` + `init.recovery.usb.rc`
  drive USB entirely through `/sys/class/android_usb/android0/*`
  — the **legacy android gadget, removed from mainline** (pmos
  6.11 config has configfs only; kern's own
  `hammerhead-keep.list` documents that working TWRP kernels
  require `CONFIG_USB_G_ANDROID=y`).
- `sbin/adbd` uses `/dev/usb-ffs/adb/ep[0-2]` (functionfs endpoint
  itself exists upstream, but gadget *composition* via android_usb
  sysfs does not), and the recovery binary references
  android_usb mass-storage paths plus qseecomd/keymaster HALs for
  the 3.4 QSEECOM stack.
- Core syscalls/bionic would mostly run, but gadget, init/ueventd
  and minui assumptions are Android-9-on-3.4 through and through.
  kern's own docs already mark this variant deprecated/dev-only
  with bare as the successor.

Decision: mainline work targets the **bare variant only**. The
recovery variant stays a 3.4 artefact; if an adb recovery is ever
needed on mainline, the answer is a modern Lineage recovery
(Android phase), not resurrecting 2019 TWRP.

## 17. Project structure: keep 3.4 kern working

**Same tree, additive variant — do not clone.** kern-nexus
already parameterises everything needed (`scripts/build-kernel.sh`
honours `KERNEL_TREE`, `PROFILE`, `KEEPLISTS`, `DEFCONFIG_NAME`;
variants bare/recovery already coexist):

1. Kernel tree location (decided 2026-12-14): **new dir in this
   project, `/home/user/Develop/src/android-nexus/linux/`**
   — *not* a remote added to kern-nexus's `linux/`. That submodule
   is pinned to `eugenesan/android_kernel_lge_hammerhead`
   `airgap-cam-wipe` (3.4); switching it to a mainline branch would
   change the submodule pointer, break the default 3.4 build, and
   force unrelated-history checkouts in one working tree. A sibling
   clone works today with zero kern-nexus changes because
   `scripts/build-kernel.sh` already honours `KERNEL_TREE`
   (profiles stay in kern-nexus `components/linux/profiles/`):
   `KERNEL_TREE=$PWD/linux bash ../kern-nexus/scripts/build-kernel.sh …`
   (one plumbing fix needed later: `build-image-bare.sh:197`
   hardcodes `$ROOT/linux/usr/gen_init_cpio.c`).
   Actual setup (owner-created 2026-12-14): fork
   `eugenesan/linux-msm8974` of `msm8974-mainline/linux`, cloned
   to `linux/` here with remotes `origin` (kernel.org stable),
   `msm8974-mainline` (upstream), `eugenesan` (fork). Checked out
   branch **`hammerhead/6.16`** @ `888dd1973524` (6.16.12-msm8974)
   from `qcom-msm8974-6.16.y` — upstream's default branch,
   superseding the earlier "prove on pmos 6.11.4 first" idea
   (the 6.11.4 pmos config remains a symbol reference; the
   in-tree `msm8974_defconfig` already has `EXT2_FS=y`,
   `LEDS_QCOM_LPG=y`, `INPUT_PM8941_PWRKEY=y`).
   Later: `hammerhead/7.3` from stable `v7.3.y` for parity.
   Exact layout in `README.md` §"Kernel tree (K1)".
   Migration after K1 proof: add the same fork as a kern-nexus
   submodule `linux-mainline/` and drop the sibling clone.
2. **Default build stays bit-for-bit the 3.4 path**: `KERNEL_TREE`
   unset → current behaviour, published artifact names unchanged.
   Mainline builds write to a distinct `KERN_NEXUS_BUILD` subdir
   and distinct image names (`kern-nexus-bare-mainline-*.img`);
   the publish step must never overwrite 3.4 published images.
3. Prefer **runtime fallbacks** in BSP (tty name, event-by-name,
   sysfs names, fb bridge) over `#ifdef`s — one kern binary then
   boots both kernels, which is itself the strongest parity test,
   and the fallbacks improve 3.4 robustness too (merge those to
   master promptly). Reserve compile-time switches for the
   camera backend (K2: camera_v2 vs V4L2 camd).
4. Work on a topic branch (`mainline-k1`), keep
   `scripts/test.sh` host suites green throughout; 3.4 release
   images remain buildable from master at every point (rollback =
   `fastboot boot` the existing published recovery image).
5. Clone the project only if the camera backend (K2) forces
   divergent `kern/` subtree changes — not expected.

## Appendix: sources

Local:
- `../krux-nexus/linux/arch/arm/boot/dts/msm8974-hammerhead*` (3.4 DTS, hardware inventory)
- `../krux-nexus/artifacts/lineage-23.2-20261128-…signed.zip` (boot.img v0 analysis, OTA metadata)
- `../gtaxlwifi/gtaxlwifi-lineageos` (README, docs/SETUP.md, docs/INSTALL.md, local_manifests)

Upstream:
- acroreiser `android_device_lge_hammerhead` / `android_vendor_lge` / `android_kernel_lge_hammerhead` (lineage-23.2): BoardConfig.mk, device.mk, hammerhead-vendor.mk, Makefile (3.4.113)
- torvalds/linux `qcom-msm8974-lge-nexus5-hammerhead.dts`, `qcom-msm8974.dtsi`
- msm8974-mainline/linux `qcom-msm8974-6.16.y` (hammerhead GPU DTS commit)
- postmarketOS pmaports: `device/testing/device-lg-hammerhead` (deviceinfo: appended DTB, lk2nd), `device/testing/linux-postmarketos-qcom-msm8974` (6.11.4-msm8974), firmware packages
- LineageOS: `android_device_mainline_common` (README, optional/README, BoardConfigMainlineCommon.mk), `android_device_mainline_qcom-common` (BoardConfigMainlineQcomCommon.mk, soc/README), `android_kernel_mainline_configs` (fragments incl. CONFIG_ARM-y), Changelog 30 (mainline support, kernel ≥5.4 eBPF requirement)
- alessandro-fontana: `android_device_samsung_gtaxlwifi` (BoardConfig.mk, README), `gtaxlwifi-lineageos`
- denizkoekden `gtelwifi-mainline` branch `lineageos` (README, device/samsung/gtelwifi BoardConfig.mk/device.mk, kernel config merge notes) — armv7 LineageOS 24 proof
- Android 17 armv7 support (§12): `LineageOS/android_build` lineage-24.0 (`target/product/aosp_arm.mk`, `target/board/module_arm/BoardConfig.mk`), Android 17 CDD §7.6.1 (32-bit-only handhelds), `android_kernel_mainline_configs` lineage-24.0 `CONFIG_ARM-y.config`, sonseh/fire-hd8-karnak-lineage README (LineageOS 24.0 armv7 on 32-bit kernel, working list)
- masneyb `nexus-5-upstream` + En Ser Labs `enser.io/labs/nexus-5` (6.16.12 live status; note its camera/NFC chip names are wrong vs the 3.4 DTS)
- lk2nd (msm8916-mainline) devices list: hammerhead supported
- CAMSS RFC (Luca Weiss, 2022, lore) and 2026 Qualcomm msm8974 IOMMU series (lore); Lumia 1520 mainline (WCD9320 SLIMbus progress, 2026)
